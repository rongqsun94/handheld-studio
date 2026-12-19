import CoreGraphics
import Foundation
import RetroBridge
import StudioCoreSupport

/// Runs one acknowledged job at a time for per-frame input, recording or rewind.
final class MacFrameWorker: @unchecked Sendable {
    struct Recording: Sendable {
        let previousImage: CGImage?
        let includesAudio: Bool
    }

    struct Playback: Sendable {
        let controls: MacInputRouter.Snapshot
        let replayInput: InputReplay.Frame?
        let frames: Int
        let startingFrame: Int
        let rewindInterval: Int?
        let cameraPixels: Data?
        let microphone: DSMicrophoneController.FrameInput?
        let collectPrinterOutput: Bool
        let afterSequence: UInt64?
        let displayMode: MacCoreSession.DisplayMode
        let recording: Recording?
        let speakerEpoch: UInt64?
        let cancellation: Cancellation?
    }

    struct PlaybackDelivery: Sendable {
        var frames = 0
        var image: MacCoreSession.DisplayFrame?
        var recordingImage: CGImage?
        var printStrips: [MacCoreSession.PrinterStrip] = []
        var producedAt: UInt64?
        var samples: [Int16] = []
        var speakerEpoch: UInt64?
        var checkpoint: RewindHistory.Checkpoint?
        var acceptedCameraFrame = false
        var rejectedMicrophone: UUID?
        var failure: String?
    }

    /// Cancellation wins only before the worker begins to apply the checkpoint.
    final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        func cancel() { lock.withLock { cancelled = true } }

        var isCancelled: Bool { lock.withLock { cancelled } }
    }

    struct RewindRequest: Sendable {
        let checkpoint: RewindHistory.Checkpoint
        let cancellation = Cancellation()

        init(_ checkpoint: RewindHistory.Checkpoint) { self.checkpoint = checkpoint }
    }

    enum RewindDelivery: Sendable {
        case cancelled, unreadable, stateRejected, redrawFailed
        case redrawn(MacCoreSession.DisplayFrame?)
    }

    enum Delivery: Sendable {
        case playback(PlaybackDelivery)
        case rewind(RewindDelivery)
    }

    let id = UUID()
    private let session: MacCoreSession
    private let performance: EmulationPerformance?
    private let deliveryReady: @Sendable (UUID) -> Void
    private let lock = NSLock()
    private enum Progress {
        case idle, running, ready(Delivery)
    }
    private var progress = Progress.idle

    init(session: MacCoreSession, performance: EmulationPerformance?,
         deliveryReady: @escaping @Sendable (UUID) -> Void) {
        self.session = session
        self.performance = performance
        self.deliveryReady = deliveryReady
    }

    func submit(_ playback: Playback) {
        submit { [self] core in .playback(run(playback, on: core)) }
    }

    func submit(_ rewind: RewindRequest) {
        submit { [self] core in
            guard !rewind.cancellation.isCancelled else { return .rewind(.cancelled) }
            return .rewind(runRewind(rewind.checkpoint, on: core))
        }
    }

    private func submit(_ operation: @escaping @Sendable (OpaquePointer) -> Delivery) {
        let admitted = lock.withLock {
            guard case .idle = progress else { return false }
            progress = .running
            return true
        }
        guard admitted else { return }
        session.perform { [self] core in
            let delivery = operation(core)
            lock.withLock { progress = .ready(delivery) }
            deliveryReady(id)
        }
    }

    /// Used by synchronous transitions before they mutate or close the core.
    func waitForAcceptedFrame() {
        let running = lock.withLock {
            if case .running = progress { return true }
            return false
        }
        if running { session.access { _ in () } }
    }

    func takeDelivery() -> Delivery? {
        lock.withLock {
            guard case .ready(let delivery) = progress else { return nil }
            progress = .idle
            return delivery
        }
    }

    private func run(_ request: Playback, on core: OpaquePointer) -> PlaybackDelivery {
        var result = PlaybackDelivery()
        if let pixels = request.cameraPixels {
            result.acceptedCameraFrame = ThreeDSCameraController.writeGuestFrame(pixels, to: core)
            if !result.acceptedCameraFrame { _ = ThreeDSCameraController.writeGuestFrame(nil, to: core) }
        }
        guard request.frames > 0, request.cancellation?.isCancelled != true else { return result }
        if case .live(let id, let samples)? = request.microphone,
           !DSMicrophoneController.pushLiveSamples(samples, to: core) {
            _ = rb_set_microphone_live(core, false)
            result.rejectedMicrophone = id
        }
        if let motion = request.controls.motion { _ = rb_set_3ds_motion(core, motion) }
        request.controls.analog?.apply(to: core)
        rb_set_fast_forward(core, request.frames > 1)
        if let second = request.controls.secondButtons { rb_set_second_input(core, second) }
        CoreFrameExecution.apply(request.replayInput?.emulationInput ?? request.controls.primary, to: core)
        for index in 0..<request.frames {
            if request.cancellation?.isCancelled == true { break }
            if case .pressedFrames(let count)? = request.microphone { rb_set_microphone_pressed(core, index < count) }
            let failure = CoreFrameExecution.run(core, performance: performance)
            if request.collectPrinterOutput {
                result.printStrips.append(contentsOf: MacCoreSession.drainPrinter(from: core))
            }
            if let failure {
                result.failure = failure.diagnostic ?? "内核运行时出错。"
                return result
            }
            result.frames += 1
            if RewindHistory.shouldSample(frame: request.startingFrame + result.frames, interval: request.rewindInterval),
               let checkpoint = MacCoreSession.captureRewindCheckpoint(from: core) {
                result.checkpoint = checkpoint
            }
        }
        // A completed replay frame needs its picture even when pause discards its presentation.
        guard result.frames > 0, request.replayInput != nil || request.cancellation?.isCancelled != true else { return result }
        let mode = request.recording == nil && request.replayInput == nil ? request.displayMode : .raster
        result.image = session.displayFrame(from: core, after: request.afterSequence, mode: mode, performance: performance)
        if result.image != nil, performance != nil { result.producedAt = DispatchTime.now().uptimeNanoseconds }
        if let recording = request.recording {
            // A repeated Libretro video frame still advances the recording's audio and guest time.
            if case .raster(let raster)? = result.image { result.recordingImage = raster.image }
            else { result.recordingImage = recording.previousImage }
        }
        if request.recording?.includesAudio == true ||
            (request.speakerEpoch != nil && request.cancellation?.isCancelled != true) {
            result.samples = MacCoreSession.copyAudio(from: core)
        }
        result.speakerEpoch = request.speakerEpoch
        return result
    }

    private func runRewind(_ checkpoint: RewindHistory.Checkpoint, on core: OpaquePointer) -> RewindDelivery {
        let previousSequence = rb_frame_sequence(core)
        let restore: () -> RewindDelivery? = {
            guard let bytes = checkpoint.decoded() else { return .unreadable }
            return CoreSessionData.restoreState(bytes, to: core) ? nil : .stateRejected
        }
        let failure = if let performance { performance.measure(.snapshot, restore) } else { restore() }
        if let failure { return failure }
        CoreFrameExecution.apply(EmulationInput(), to: core)
        guard CoreFrameExecution.run(core, performance: performance) == nil else { return .redrawFailed }
        return .redrawn(session.displayFrame(from: core, after: previousSequence, mode: .raster, performance: performance))
    }
}
