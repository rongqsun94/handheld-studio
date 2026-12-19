import Combine
import CoreGraphics
import CryptoKit
import Foundation
import RetroBridge
import StudioCoreSupport

enum InputReplayMode {
    case idle, recording, playing, finished

    var isPlayback: Bool { self == .playing || self == .finished }
}

enum InputReplaySessionIssue: Error, Equatable {
    case cannotCaptureState, cannotReadCartridgeSave, cartridgeSaveMismatch, incompatibleRecording, unavailable
    case cannotStart, cannotRecoverProgress, dsGameNotRunning, dsSymlink, cannotRestoreDSState, cannotRestoreDSMicrophone
}

struct InputReplayCoreCheckpoint: Sendable {
    let state: Data
    let memory: [UInt32: Data]

    static func capture(in core: OpaquePointer, memoryIDs: [UInt32]) throws -> Self {
        guard let state = try? CoreSessionData.readState(from: core) else {
            throw InputReplaySessionIssue.cannotCaptureState
        }
        var memory: [UInt32: Data] = [:]
        for id in memoryIDs where rb_memory_size(core, id) > 0 {
            guard let bytes = CoreSessionData.readMemory(id, from: core) else {
                throw InputReplaySessionIssue.cannotReadCartridgeSave
            }
            memory[id] = bytes
        }
        return Self(state: state, memory: memory)
    }

    func restore(to core: OpaquePointer) -> Bool {
        CoreSessionData.restoreState(state, to: core) &&
            memory.allSatisfy { CoreSessionData.writeMemory($0.value, id: $0.key, to: core) }
    }

    fileprivate func checkMemoryLayout(_ imported: Self) throws {
        guard imported.memory.count == memory.count,
              imported.memory.allSatisfy({ memory[$0.key]?.count == $0.value.count }) else {
            throw InputReplaySessionIssue.cartridgeSaveMismatch
        }
    }
}

struct InputReplayIdentity: Sendable {
    let compatibility: StateCompatibility
    let content: String

    private func read(from url: URL) throws -> InputReplay {
        let replay = try InputReplay.read(from: url)
        guard compatibility.acceptsReplay(replay.coreID), replay.romID == content else {
            throw InputReplaySessionIssue.incompatibleRecording
        }
        return replay
    }

    func readInBackground(from url: URL) async throws -> InputReplay {
        try await Task.detached(priority: .userInitiated) { try read(from: url) }.value
    }
}

struct InputReplayRecordingSource: Sendable {
    let identity: InputReplayIdentity
    let memoryIDs: [UInt32]
    let usesDS: Bool
    let suspendMetal: Bool

    func capture(in core: OpaquePointer) throws -> InputReplay {
        let state = try InputReplayCoreCheckpoint.capture(in: core, memoryIDs: memoryIDs)
        let recording = try InputReplay(coreID: identity.compatibility.buildID, romID: identity.content,
                                        initialState: state.state, initialMemory: state.memory)
        if usesDS { DSInputReplayCore.useDeterministicRecordingClock(in: core, suspendMetal: suspendMetal) }
        return recording
    }
}

@MainActor
final class InputReplaySession: ObservableObject {
    struct Checkpoint {
        let core: InputReplayCoreCheckpoint
        let picture: VideoFrame?
        let paused: Bool
        let speed: Int

        func restoreInBackground(in session: MacCoreSession) async throws -> Bool {
            let checkpoint = core
            return try await session.command { checkpoint.restore(to: $0) }
        }
    }

    /// Pairs a validated replay with the live progress needed to undo a partial native restore.
    struct PreparedPlayback {
        enum Application: Sendable { case applied, rolledBack, recoveryFailed }

        let original: Checkpoint
        let initialCore: InputReplayCoreCheckpoint
        fileprivate let replay: InputReplay

        init(_ replay: InputReplay, returningTo original: Checkpoint) throws {
            let initialCore = InputReplayCoreCheckpoint(state: replay.initialState, memory: replay.initialMemory)
            try original.core.checkMemoryLayout(initialCore)
            self.original = original
            self.initialCore = initialCore
            self.replay = replay
        }

        func applyInBackground(in session: MacCoreSession) async throws -> Application {
            let initial = initialCore
            let rollback = original.core
            return try await session.command { core in
                if initial.restore(to: core) { return .applied }
                return rollback.restore(to: core) ? .rolledBack : .recoveryFailed
            }
        }
    }

    fileprivate struct RecordingExport: Sendable {
        let id: UUID
        let replay: InputReplay
        let destination: URL
        let lastFrame: CGImage?
        let previousSpeed: Int

        func write() throws -> SavedRecording {
            guard replay.frameCount > 0 else {
                return SavedRecording(id: id, url: nil, previousSpeed: previousSpeed)
            }
            var output = replay
            output.finalFrameDigest = InputReplaySession.pictureDigest(lastFrame)
            try output.write(to: destination)
            return SavedRecording(id: id, url: destination, previousSpeed: previousSpeed)
        }
    }

    struct SavedRecording: Sendable {
        let id: UUID
        let url: URL?
        let previousSpeed: Int
    }

    enum FinalFrame {
        case unavailable, matches, differs
    }

    @Published private(set) var mode: InputReplayMode = .idle
    @Published private(set) var frame = 0
    @Published private(set) var frameCount = 0

    private final class Recording {
        let id = UUID()
        let url: URL
        let previousSpeed: Int
        var replay: InputReplay

        init(url: URL, previousSpeed: Int, replay: InputReplay) {
            self.url = url
            self.previousSpeed = previousSpeed
            self.replay = replay
        }
    }

    private struct Playback {
        var cursor: InputReplay.Cursor
        let expectedDigest: Data?
        let checkpoint: Checkpoint
    }

    private var recording: Recording?
    private var playback: Playback?
    private var pendingExport: PendingInputReplayExport?
    private var gameProfile: (compatibility: StateCompatibility, romID: String, systemID: String, dsPaths: MacGameLaunch.DSPaths?)?
    private var isolatedDirectory: DSReplayDirectory?
    var dsPaths: MacGameLaunch.DSPaths? { gameProfile?.dsPaths }
    var isIsolatedDSPlayback: Bool { isolatedDirectory != nil }
    var returnCheckpoint: Checkpoint? { playback?.checkpoint }
    var recordingLimitReached: Bool { recording.map { $0.replay.frameCount >= InputReplay.maximumFrames } ?? false }
    var playbackHasEnded: Bool { playback?.cursor.remainingFrames == 0 }


    func setGame(compatibility: StateCompatibility, romID: String, systemID: String?, dsPaths: MacGameLaunch.DSPaths?) {
        gameProfile = (compatibility, romID, systemID ?? "", dsPaths)
    }

    func endGame() {
        takeIsolatedDirectory()?.remove()
        gameProfile = nil
        reset()
    }

    func takeIsolatedDirectory() -> DSReplayDirectory? {
        defer { isolatedDirectory = nil }
        return isolatedDirectory
    }

    func adoptIsolatedCore(_ isolated: DSInputReplayCore.Isolated) -> DSInputReplayCore.Prepared {
        isolatedDirectory = isolated.directory
        return isolated.core
    }

    func identity(cheats: [GameCheat]) throws -> InputReplayIdentity {
        guard let gameProfile else { throw InputReplaySessionIssue.unavailable }
        let codes = try JSONEncoder().encode(cheats.filter(\.enabled).map(\.code))
        let content = [gameProfile.romID, gameProfile.systemID, SHA256.hash(data: codes).description].joined(separator: "/")
        return InputReplayIdentity(compatibility: gameProfile.compatibility, content: content)
    }

    func captureCheckpointInBackground(in session: MacCoreSession, memoryIDs: [UInt32], video: MacVideoPresentation,
                                       paused: Bool, speed: Int) async throws -> Checkpoint {
        let metal = video.metalFrame
        let software = video.frame?.softwareRaster
        let retainedPicture = software == nil ? video.frame : nil
        let layout = session.screenLayout
        let captured = try await session.command { core -> (checkpoint: InputReplayCoreCheckpoint, picture: CPUFrame?, pixels: Data?) in
            let checkpoint = try InputReplayCoreCheckpoint.capture(in: core, memoryIDs: memoryIDs)
            if let visible = metal?.copyRaster(from: core, layout: layout) { return (checkpoint, visible.picture, visible.pixels) }
            if let visible = software?.copyForCPU() { return (checkpoint, CPUFrame(visible.image, layout: layout), visible.pixels) }
            return (checkpoint, nil, nil)
        }
        let picture = captured.picture.map { VideoFrame($0, pixels: captured.pixels) } ?? retainedPicture
        return Checkpoint(core: captured.checkpoint, picture: picture, paused: paused, speed: speed)
    }

    func startRecording(_ replay: InputReplay, to url: URL, previousSpeed: Int) {
        recording = Recording(url: url, previousSpeed: previousSpeed, replay: replay)
        mode = .recording
    }

    func finishRecordingForSynchronousClose(in session: MacCoreSession?, picture: () -> CGImage?) throws -> SavedRecording? {
        if let pendingExport {
            if pendingExport.result == nil { session?.access { _ in () } }
            _ = try finishPendingExport(pendingExport)
            // Retirement is already underway. Joining the write need not restore live DS options.
            return nil
        }
        guard let export = prepareRecordingExport(lastFrame: picture) else { return nil }
        let saved = try export.write()
        try finishRecordingExport(saved)
        return saved
    }

    func exportRecordingInBackground(in session: MacCoreSession, lastFrame: CGImage?) async throws -> SavedRecording? {
        try Task.checkCancellation()
        guard pendingExport == nil else { throw CancellationError() }
        guard let recording = prepareRecordingExport(lastFrame: { lastFrame }) else { return nil }
        let pending = PendingInputReplayExport(recording, in: session)
        pendingExport = pending
        defer {
            if pendingExport === pending { pendingExport = nil }
        }
        // Once the FIFO admits the write, retirement and explicit stop share the same completion.
        try await session.command { _ in () }
        return try finishPendingExport(pending)
    }

    private func prepareRecordingExport(lastFrame: () -> CGImage?) -> RecordingExport? {
        guard let recording else { return nil }
        return RecordingExport(id: recording.id, replay: recording.replay, destination: recording.url,
                               lastFrame: lastFrame(), previousSpeed: recording.previousSpeed)
    }

    private func finishRecordingExport(_ saved: SavedRecording) throws {
        guard recording?.id == saved.id else { throw CancellationError() }
        reset()
    }

    private func finishPendingExport(_ pending: PendingInputReplayExport) throws -> SavedRecording? {
        guard pendingExport === pending else { return nil }
        pendingExport = nil
        guard let result = pending.result else { throw CancellationError() }
        let saved = try result.get()
        try finishRecordingExport(saved)
        return saved
    }

    func startPlayback(_ prepared: PreparedPlayback) {
        let replay = prepared.replay
        playback = Playback(cursor: replay.makeCursor(), expectedDigest: replay.finalFrameDigest, checkpoint: prepared.original)
        frameCount = replay.frameCount
        mode = .playing
    }

    func nextInput(or live: InputReplay.Frame) -> InputReplay.Frame {
        playback?.cursor.currentFrame ?? live
    }

    func didRunFrame(_ input: InputReplay.Frame) {
        if let recording, recording.replay.append(input) {
            frame = recording.replay.frameCount
        } else if let expected = playback?.cursor.next() {
            assert(expected == input, "The worker must commit the replay input selected for its frame.")
            frame += 1
        }
    }

    func finishPlayback(lastFrame: CGImage?) -> FinalFrame {
        mode = .finished
        guard let expected = playback?.expectedDigest else { return .unavailable }
        return Self.pictureDigest(lastFrame) == expected ? .matches : .differs
    }

    func interruptPlayback() {
        if mode == .playing { mode = .finished }
    }

    func reset() {
        recording = nil
        playback = nil
        mode = .idle
        frame = 0
        frameCount = 0
    }

    nonisolated private static func pictureDigest(_ image: CGImage?) -> Data? {
        guard let image, let pixels = image.dataProvider?.data else { return nil }
        var digest = SHA256()
        let shape = [UInt32(image.width).littleEndian, UInt32(image.height).littleEndian]
        shape.withUnsafeBytes { digest.update(bufferPointer: $0) }
        digest.update(data: pixels as Data)
        return Data(digest.finalize())
    }
}

/// The outgoing core's FIFO lets async retirement and synchronous termination await the same write.
private final class PendingInputReplayExport: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: Result<InputReplaySession.SavedRecording, any Error>?

    init(_ recording: InputReplaySession.RecordingExport, in session: MacCoreSession) {
        session.perform { [self] _ in
            let result = Result { try recording.write() }
            lock.withLock { outcome = result }
        }
    }

    var result: Result<InputReplaySession.SavedRecording, any Error>? {
        lock.withLock { outcome }
    }
}
