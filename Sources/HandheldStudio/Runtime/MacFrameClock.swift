import Dispatch
import Foundation
import RetroBridge
import StudioCoreSupport

/// Paces continuously playing games. The timer submits at most one job to the core's
/// worker, so a slow frame cannot backlog input or starve a queued core command.
final class MacFrameClock: @unchecked Sendable {
    struct Input: Sendable {
        let controls: MacInputRouter.Snapshot
        let multiplier: Int
        let muted: Bool
        let rewindInterval: Int?
        let displayMode: MacCoreSession.DisplayMode

        var producesAudio: Bool { !muted && multiplier == 1 }
    }

    struct Delivery: Sendable {
        var frames = 0
        var image: MacCoreSession.DisplayFrame?
        var frameProducedAt: UInt64?
        var checkpoint: RewindHistory.Checkpoint?
        var failure: String?
    }

    let id = UUID()
    private let session: MacCoreSession
    private let timer: DispatchSourceTimer
    private let audio: AudioOutput
    private let performance: EmulationPerformance?
    private let beforeAudioEnqueue: (@Sendable () -> Void)?
    private let deliveryReady: @Sendable (UUID) -> Void
    private let scheduler = ContinuousFrameScheduler(Playback())

    private struct Playback: Sendable {
        var input: Input?
        var generation: UInt64 = 0
        var audioEpoch: UInt64 = 0
        var delivery = Delivery()
        var notified = false
        var completed: UInt64 = 0
    }

    // Only touched by a core-worker job.
    private var lastInterval: (generation: UInt64, start: UInt64, displayMode: MacCoreSession.DisplayMode)?
    private var lastImage: UInt64?
    private var frameNumber = 0

    init(session: MacCoreSession, fps: Double, audio: AudioOutput, performance: EmulationPerformance?,
         beforeAudioEnqueue: (@Sendable () -> Void)? = nil,
         deliveryReady: @escaping @Sendable (UUID) -> Void) {
        self.session = session
        self.audio = audio
        self.performance = performance
        self.beforeAudioEnqueue = beforeAudioEnqueue
        self.deliveryReady = deliveryReady
        let queue = DispatchQueue(label: "HandheldStudio.mac-frame-clock", qos: .userInteractive)
        timer = EmulationFrameTimer.make(fps: fps, on: queue)
        timer.setEventHandler { [weak self] in self?.scheduleFrame() }
        timer.resume()
    }

    deinit { timer.cancel() }

    var completedFrames: UInt64 { scheduler.withState { $0.completed } }
    var hasFrameInFlight: Bool { scheduler.hasPendingFrame }

    func submit(_ input: Input, clearingAudio: Bool = false) {
        scheduler.withState { state in
            if clearingAudio || (state.input?.producesAudio == true && !input.producesAudio) {
                // Retire audio from the in-flight frame while preserving its video and guest time.
                state.audioEpoch &+= 1
                audio.clear()
            }
            state.input = input
        }
    }

    /// A session command following this call observes the last in-flight frame. No timer job
    /// from this playback generation may publish after the command starts.
    func stop() {
        if suspend() { scheduler.waitForAcceptedFrame() }
    }

    /// Prevent further submissions immediately. A queued core command provides its own barrier.
    @discardableResult
    func suspend(discardingVideo: Bool = false) -> Bool {
        scheduler.retire { state in
            state.input = nil
            state.generation &+= 1
            if discardingVideo {
                state.delivery.image = nil
                state.delivery.frameProducedAt = nil
            }
        }
    }

    func takeDelivery() -> Delivery {
        scheduler.withState { state in
            let result = state.delivery
            state.delivery = Delivery()
            state.notified = false
            return result
        }
    }

    private func scheduleFrame() {
        scheduler.enqueue({ $0.input == nil ? nil : $0.generation }) { [weak self] current in
            guard let self else { return }
            if !session.withOpenHandleOnWorker({ self.run($0, generation: current) }) {
                suspend()
            }
        }
    }

    private func run(_ core: OpaquePointer, generation current: UInt64) {
        guard let (input, acceptedAudioEpoch) = scheduler.withState({ state -> (Input, UInt64)? in
            guard current == state.generation, let input = state.input else { return nil }
            return (input, state.audioEpoch)
        }) else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        if let lastInterval, lastInterval.generation == current {
            performance?.record(.frameInterval, nanoseconds: now - lastInterval.start)
        }
        if lastInterval?.generation != current || lastInterval?.displayMode != input.displayMode { lastImage = nil }
        lastInterval = (current, now, input.displayMode)
        if let motion = input.controls.motion { _ = rb_set_3ds_motion(core, motion) }
        input.controls.analog?.apply(to: core)
        rb_set_fast_forward(core, input.multiplier > 1)
        CoreFrameExecution.apply(input.controls.primary, to: core)

        var result = Delivery()
        for _ in 0..<input.multiplier {
            guard scheduler.withState({ current == $0.generation }) else { break }
            if let failure = CoreFrameExecution.run(core, performance: performance) {
                result.failure = failure.diagnostic ?? "内核运行时出错。"
                break
            }
            result.frames += 1
            frameNumber += 1
            if RewindHistory.shouldSample(frame: frameNumber, interval: input.rewindInterval),
               let checkpoint = MacCoreSession.captureRewindCheckpoint(from: core) {
                result.checkpoint = checkpoint
            }
        }
        if result.frames > 0, scheduler.withState({ current == $0.generation }) {
            if input.producesAudio {
                _ = CoreFrameExecution.withAudioSamples(from: core) { samples, frames in
                    beforeAudioEnqueue?()
                    // Serialize the bounded write with input changes and suspension.
                    let enqueued = scheduler.withState { state in
                        guard current == state.generation, acceptedAudioEpoch == state.audioEpoch else { return false }
                        audio.enqueue(samples, frames: frames)
                        return true
                    }
                    if enqueued { performance?.noteCoreAudio(frames: frames) }
                }
            }
            result.image = session.displayFrame(from: core, after: lastImage, mode: input.displayMode,
                                                performance: performance)
            if let image = result.image {
                lastImage = image.sequence
                if performance != nil { result.frameProducedAt = DispatchTime.now().uptimeNanoseconds }
            }
        }
        publish(result, generation: current)
    }

    private func publish(_ result: Delivery, generation current: UInt64) {
        let shouldNotify = scheduler.withState { state in
            state.completed += UInt64(result.frames)
            state.delivery.frames += result.frames
            guard current == state.generation else { return false }
            if let failure = result.failure {
                state.input = nil
                state.delivery.failure = failure
            }
            if let image = result.image {
                state.delivery.image = image
                state.delivery.frameProducedAt = result.frameProducedAt
            }
            // A stalled UI holds only the latest rewind point in addition to the visible frame.
            if let checkpoint = result.checkpoint { state.delivery.checkpoint = checkpoint }
            guard !state.notified else { return false }
            state.notified = true
            return true
        }
        if shouldNotify { deliveryReady(id) }
    }
}
