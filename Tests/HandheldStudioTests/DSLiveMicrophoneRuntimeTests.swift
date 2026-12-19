import AVFAudio
import Foundation
import RetroBridge
import Testing
@testable import HandheldStudio

private let microphoneROM = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: ".build/ds-microphone-fixture/microphone.nds")

@MainActor
private final class FakeDSLiveMicrophone: DSLiveMicrophone {
    private let delayed: Bool
    private let failsOnRead: Bool
    private var permission: CheckedContinuation<Void, Never>?
    private(set) var reads = 0
    private(set) var stops = 0
    var amplitude: Int16
    var waitingForPermission: Bool { permission != nil }

    init(delayed: Bool = false, failsOnRead: Bool = false, amplitude: Int16 = 6900) {
        self.delayed = delayed
        self.failsOnRead = failsOnRead
        self.amplitude = amplitude
    }

    func start() async throws {
        if delayed { await withCheckedContinuation { permission = $0 } }
    }

    func takeSamples() throws -> [Int16] {
        reads += 1
        if failsOnRead { throw StudioError("Microphone capture failed") }
        return (0..<806).map { $0 / 32 % 2 == 0 ? amplitude : -amplitude }
    }

    func stop() { stops += 1 }

    func permit() {
        permission?.resume()
        permission = nil
    }
}

@Test @MainActor
func dsMicrophonePulseSchedulesTheReleaseFrame() throws {
    let microphone = DSMicrophoneController()
    #expect(!microphone.needsManualFrames)
    microphone.pulse(framesPerSecond: 2)
    #expect(microphone.needsManualFrames)
    #expect(try microphone.prepareFrameInput(held: false, frames: 1) == .pressedFrames(1))
    microphone.pulse(framesPerSecond: 2)
    #expect(try microphone.prepareFrameInput(held: false, frames: 1) == .pressedFrames(1))
    #expect(try microphone.prepareFrameInput(held: false, frames: 1) == .pressedFrames(1))
    #expect(microphone.needsManualFrames)
    #expect(try microphone.prepareFrameInput(held: false, frames: 1) == .pressedFrames(0))
    #expect(!microphone.needsManualFrames)

    microphone.keyboardHeld = true
    #expect(microphone.needsManualFrames)
    #expect(try microphone.prepareFrameInput(held: true, frames: 1) == .pressedFrames(1))
    microphone.stop(in: nil, includingLive: false)
    #expect(!microphone.needsManualFrames)
    #expect(!microphone.isPressed)
}

@Test @MainActor
func dsMicrophonePulseCountsGuestFramesAcrossFastForwardBatches() throws {
    let microphone = DSMicrophoneController()
    microphone.pulse(framesPerSecond: 4)
    #expect(try microphone.prepareFrameInput(held: false, frames: 4) == .pressedFrames(4))
    #expect(microphone.isPressed)
    #expect(try microphone.prepareFrameInput(held: false, frames: 2) == .pressedFrames(2))
    #expect(microphone.needsManualFrames)
    #expect(try microphone.prepareFrameInput(held: false, frames: 4) == .pressedFrames(0))
    #expect(!microphone.needsManualFrames)
    #expect(try microphone.prepareFrameInput(held: true, frames: 2) == .pressedFrames(2))
    #expect(microphone.isPressed)
}

extension RuntimeTests {
    @Test(.enabled(if: FileManager.default.isReadableFile(atPath: microphoneROM.path)))
    @MainActor
    func dsMicrophoneStopClearsNativePressAfterQueuedReleaseIsCanceled() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "HandheldDSMicRelease-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let core = try StudioPaths(data: directory).dsCore(resolution: .native)
        let session = try MacCoreSession.open { error in
            rb_create(core.path, microphoneROM.path, directory.path, directory.path, &error, error.count)
        }
        defer { session.close() }
        try #require(session.metadata.microphoneRate > 0)

        let microphone = DSMicrophoneController()
        let worker = MacFrameWorker(session: session, performance: nil) { _ in }
        let controls = MacInputRouter().snapshot(platform: nil, secondPlayer: false, dsLinkRole: nil)
        let press = try microphone.prepareFrameInput(held: true, frames: 60)
        worker.submit(.init(controls: controls, replayInput: nil, frames: 60, startingFrame: 0,
                            rewindInterval: nil, cameraPixels: nil, microphone: press, collectPrinterOutput: false,
                            afterSequence: nil, displayMode: .raster, recording: nil, speakerEpoch: nil, cancellation: nil))
        try await session.command { _ in () }
        guard case .playback(let pressed)? = worker.takeDelivery(), case .raster(let picture)? = pressed.image else {
            Issue.record("The DS did not render its microphone meter while pressed.")
            return
        }
        try #require(pressed.frames == 60 && microphoneMeterShowsSignal(picture.pixels, stride: picture.image.bytesPerRow) == true)

        do {
            let gate = MacCoreWorkerGate()
            defer { gate.release() }
            try await gate.waitUntilHeld()
            let release = try microphone.prepareFrameInput(held: false, frames: 1)
            try #require(release == .pressedFrames(0) && !microphone.isPressed)
            let cancellation = MacFrameWorker.Cancellation()
            worker.submit(.init(controls: controls, replayInput: nil, frames: 1, startingFrame: pressed.frames,
                                rewindInterval: nil, cameraPixels: nil, microphone: release, collectPrinterOutput: false,
                                afterSequence: nil, displayMode: .raster, recording: nil, speakerEpoch: nil,
                                cancellation: cancellation))
            cancellation.cancel()
            microphone.stop(in: session, includingLive: false)
            try #require(gate.isHoldingWorker, "Stopping an idle-looking microphone waited for the core.")
        }

        let subsequentPicture = try #require(try await session.command { raw -> MacCoreSession.Frame? in
            // The regular frame clock does not update microphone input once the controller is idle.
            rb_set_fast_forward(raw, false)
            guard (0..<30).allSatisfy({ _ in rb_run(raw) }) else { return nil }
            return MacCoreSession.copyFrame(from: raw)
        })
        guard case .playback(let canceled)? = worker.takeDelivery() else {
            Issue.record("The queued release did not retire.")
            return
        }
        #expect(canceled.frames == 0)
        #expect(!microphone.needsManualFrames)
        #expect(microphoneMeterShowsSignal(subsequentPicture.pixels, stride: subsequentPicture.image.bytesPerRow) == false)
    }

    @Test(.enabled(if: FileManager.default.isReadableFile(atPath: microphoneROM.path)))
    @MainActor
    func dsLiveMicrophoneStopsOnPauseAndCannotResumeAClosedSession() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "HandheldDSMic-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([microphoneROM]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        #expect(runtime.supportsMicrophone)
        #expect(!runtime.dsLiveMicrophoneActive)
        let sessionID = try #require(runtime.snapshotSessionIdentity)

        let source = FakeDSLiveMicrophone(amplitude: 0)
        try await runtime.startDSLiveMicrophone(source)
        try await waitForMacCoreTestCondition("The DS guest did not render its silent microphone meter") {
            source.reads > 0 && microphoneMeterShowsSignal(runtime) == false
        }
        #expect(runtime.dsLiveMicrophoneActive)

        let frozenFrames: UInt64
        do {
            let gate = MacCoreWorkerGate()
            defer { gate.release() }
            try await gate.waitUntilHeld()
            source.amplitude = 6900
            let probe = MainRunLoopProbe()
            defer { probe.stop() }
            try await waitForMacCoreTestCondition("The live DS microphone did not queue a frame while the main run loop kept ticking") {
                gate.isHoldingWorker && runtime.hasPendingPeripheralFrame && probe.ticks >= 2
            }
            frozenFrames = runtime.completedCoreFrames
            let ticksBefore = probe.ticks
            try await waitForMacCoreTestCondition("The main run loop stalled behind a live DS microphone frame",
                                                  timeout: .milliseconds(500)) {
                gate.isHoldingWorker && probe.ticks >= ticksBefore + 4
            }
            #expect(runtime.hasPendingPeripheralFrame)
            #expect(runtime.completedCoreFrames == frozenFrames)
            #expect(microphoneMeterShowsSignal(runtime) == false)
        }
        try await waitForMacCoreTestCondition("The resumed DS guest did not show the incoming PCM waveform") {
            runtime.completedCoreFrames > frozenFrames && microphoneMeterShowsSignal(runtime) == true
        }

        runtime.releaseInput()
        #expect(runtime.dsLiveMicrophoneActive)
        runtime.togglePause()
        #expect(!runtime.dsLiveMicrophoneActive)
        #expect(source.stops == 1)
        let finalReadCount = source.reads
        try await Task.sleep(for: .milliseconds(50))
        #expect(source.reads == finalReadCount)

        runtime.togglePause()
        let switchingSource = FakeDSLiveMicrophone()
        try await runtime.startDSLiveMicrophone(switchingSource)
        try await runtime.useMicrophoneClipInBackground(nil, sessionID: sessionID)
        #expect(!runtime.dsLiveMicrophoneActive)
        #expect(switchingSource.stops == 1)

        let delayedSource = FakeDSLiveMicrophone(delayed: true)
        let startup = Task { try await runtime.startDSLiveMicrophone(delayedSource) }
        defer { delayedSource.permit() }
        for _ in 0..<100 {
            if delayedSource.waitingForPermission { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(delayedSource.waitingForPermission)
        #expect(runtime.dsLiveMicrophoneStarting)
        try await runtime.closeInBackground()
        try await runtime.openInBackground(game)
        delayedSource.permit()
        try await startup.value
        #expect(!runtime.dsLiveMicrophoneStarting)
        #expect(!runtime.dsLiveMicrophoneActive)
        #expect(delayedSource.stops == 1)
        #expect(delayedSource.reads == 0)

        let failingSource = FakeDSLiveMicrophone(failsOnRead: true)
        try await runtime.startDSLiveMicrophone(failingSource)
        for _ in 0..<100 {
            if failingSource.stops > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!runtime.dsLiveMicrophoneActive)
        #expect(failingSource.reads == 1)
        #expect(failingSource.stops == 1)
        #expect(runtime.status == "Microphone capture failed")
    }

    @Test(.enabled(if: FileManager.default.isReadableFile(atPath: microphoneROM.path)))
    @MainActor
    func dsMicrophoneClipKeepsTheRunLoopResponsiveAndReachesTheGuest() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "HandheldDSMicClip-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = directory.appending(path: "Guest Signal.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        do {
            let file = try AVAudioFile(forWriting: clip, settings: format.settings)
            let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200))
            pcm.frameLength = pcm.frameCapacity
            let channel = try #require(pcm.floatChannelData)[0]
            for index in 0..<Int(pcm.frameLength) { channel[index] = index / 24 % 2 == 0 ? 0.5 : -0.5 }
            try file.write(from: pcm)
        }

        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([microphoneROM]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        let sessionID = try #require(runtime.snapshotSessionIdentity)
        let live = FakeDSLiveMicrophone(amplitude: 0)
        try await runtime.startDSLiveMicrophone(live)
        try await waitForMacCoreTestCondition("The DS guest did not render its silent microphone meter") {
            live.reads > 0 && microphoneMeterShowsSignal(runtime) == false
        }

        await #expect(throws: StudioError.self) {
            try await runtime.useMicrophoneClipInBackground(directory.appending(path: "Unreadable.wav"), sessionID: sessionID)
        }
        #expect(runtime.dsLiveMicrophoneActive && live.stops == 0)

        do {
            let gate = MacCoreWorkerGate()
            defer { gate.release() }
            try await gate.waitUntilHeld()
            let probe = MainRunLoopProbe()
            defer { probe.stop() }
            let installation = Task { try await runtime.useMicrophoneClipInBackground(clip, sessionID: sessionID) }
            do {
                try await waitForMacCoreTestCondition("Loading DS microphone audio blocked the run loop") {
                    gate.isHoldingWorker && runtime.microphoneClipLoading && runtime.isGameTransitionInProgress && probe.ticks >= 4
                }
                #expect(runtime.microphoneClipName == nil && runtime.dsLiveMicrophoneActive)
            } catch {
                gate.release()
                _ = await installation.result
                throw error
            }
            gate.release()
            try await installation.value
        }
        #expect(runtime.microphoneClipName == clip.lastPathComponent)
        #expect(!runtime.microphoneClipLoading && !runtime.dsLiveMicrophoneActive && live.stops == 1)
        runtime.pulseMicrophone()
        try await waitForMacCoreTestCondition("The DS guest did not read the uploaded microphone audio") {
            microphoneMeterShowsSignal(runtime) == true
        }

        try await runtime.useMicrophoneClipInBackground(nil, sessionID: sessionID)
        #expect(runtime.microphoneClipName == nil)
        try await waitForMacCoreTestCondition("The DS guest still reported the previous clip after clearing it") {
            microphoneMeterShowsSignal(runtime) == false
        }
        try await runtime.closeInBackground()
        try await runtime.openInBackground(game)
        await #expect(throws: CancellationError.self) {
            try await runtime.useMicrophoneClipInBackground(clip, sessionID: sessionID)
        }
        #expect(runtime.microphoneClipName == nil)
    }
}

@MainActor
private func microphoneMeterShowsSignal(_ runtime: Runtime) -> Bool? {
    guard let frame = runtime.video.frame, frame.width == 256, frame.height == 384,
          let image = frame.full, let pixels = frame.pixels else { return nil }
    return microphoneMeterShowsSignal(pixels, stride: image.bytesPerRow)
}

private func microphoneMeterShowsSignal(_ pixels: Data, stride: Int) -> Bool? {
    // The lower screen's console prints [ and the first four level-bar cells on row seven.
    let rows = (192 + 7 * 8)..<(192 + 8 * 8)
    guard stride >= 40 * 4, pixels.count / stride >= rows.upperBound else { return nil }
    func hasInk(in columns: Range<Int>) -> Bool {
        rows.contains { row in columns.contains { pixels[row * stride + $0 * 4] > 127 } }
    }
    guard hasInk(in: 0..<8) else { return nil }
    return hasInk(in: 8..<40)
}
