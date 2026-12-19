import Combine
import Foundation
import RetroBridge

@MainActor
final class DSMicrophoneController: ObservableObject {
    enum FrameInput: Equatable, Sendable {
        case live(id: UUID, samples: [Int16])
        case pressedFrames(Int)
    }

    @Published private(set) var clipName: String?
    @Published private(set) var isPressed = false
    @Published private(set) var isStartingLive = false
    @Published private(set) var isLive = false

    var keyboardHeld = false
    var needsManualFrames: Bool { isLive || isPressed || keyboardHeld || pulseFramesRemaining > 0 }

    private var liveCapture: (id: UUID, source: any DSLiveMicrophone)?
    private var pulseFramesRemaining = 0
    private var clipDuration: Double?
    private var clipSamples: [Int16] = []

    func didInstallClip(_ samples: [Int16], name: String?, in session: MacCoreSession) {
        stop(in: session)
        clipSamples = samples
        clipDuration = name.map { _ in Double(samples.count) / Double(session.metadata.microphoneRate) }
        clipName = name
    }

    var replayClipSamples: [Int16] { clipSamples }

    func clearClip() {
        clipDuration = nil
        clipSamples = []
        clipName = nil
    }

    func pulse(framesPerSecond: Double) {
        guard liveCapture == nil, !isPressed, pulseFramesRemaining == 0 else { return }
        pulseFramesRemaining = max(1, Int(ceil((clipDuration ?? 1.5) * framesPerSecond)))
    }

    func startLive(in session: MacCoreSession, source: (any DSLiveMicrophone)?, didStart: () -> Void) async throws {
        guard liveCapture == nil else { return }
        let microphone = source ?? MacDSLiveMicrophone(sampleRate: session.metadata.microphoneRate)
        let id = UUID()
        stop(in: session)
        liveCapture = (id, microphone)
        isStartingLive = true
        do {
            try await microphone.start()
            guard liveCapture?.id == id else { return }
            let enabled = try await session.command { rb_set_microphone_live($0, true) }
            guard liveCapture?.id == id else { return }
            guard enabled else { throw StudioError("当前 DS 内核无法启动实时麦克风。") }
            isStartingLive = false
            isLive = true
            didStart()
        } catch {
            guard liveCapture?.id == id else { return }
            stopLive(in: session)
            throw error
        }
    }

    func prepareFrameInput(held: Bool, frames: Int) throws -> FrameInput {
        if let live = try liveFrameInput() { return live }
        let pressed = held ? frames : min(pulseFramesRemaining, frames)
        pulseFramesRemaining = max(0, pulseFramesRemaining - frames)
        let endsPressed = pressed == frames
        if endsPressed != isPressed { isPressed = endsPressed }
        return .pressedFrames(pressed)
    }

    func rejectFrameInput(from id: UUID) -> Bool {
        guard liveCapture?.id == id else { return false }
        return cancelLiveCapture()
    }

    nonisolated static func pushLiveSamples(_ samples: [Int16], to core: OpaquePointer) -> Bool {
        samples.isEmpty || samples.withUnsafeBufferPointer { rb_push_microphone_live(core, $0.baseAddress, $0.count) }
    }

    private func liveFrameInput() throws -> FrameInput? {
        guard isLive, let capture = liveCapture else { return nil }
        return try .live(id: capture.id, samples: capture.source.takeSamples())
    }

    func stopLive(in session: MacCoreSession?) {
        guard cancelLiveCapture() else { return }
        session?.perform { _ = rb_set_microphone_live($0, false) }
    }

    private func cancelLiveCapture() -> Bool {
        guard let capture = liveCapture else { return false }
        liveCapture = nil
        isStartingLive = false
        isLive = false
        capture.source.stop()
        return true
    }

    func stop(in session: MacCoreSession?, includingLive: Bool = true) {
        if includingLive { stopLive(in: session) }
        keyboardHeld = false
        pulseFramesRemaining = 0
        if isPressed { isPressed = false }
        guard let session, session.metadata.microphoneRate > 0 else { return }
        // A prepared release can clear isPressed before a canceled frame reaches the core.
        session.perform { rb_set_microphone_pressed($0, false) }
    }

    nonisolated static func installClip(_ samples: [Int16], in core: OpaquePointer) -> Bool {
        samples.withUnsafeBufferPointer { rb_set_microphone_clip(core, $0.baseAddress, $0.count) }
    }
}
