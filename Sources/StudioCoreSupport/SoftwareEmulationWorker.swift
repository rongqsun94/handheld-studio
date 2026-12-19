import CoreGraphics
import Foundation
import ROMCatalog

/// The emulation thread owns the core for its entire lifetime. Callers update input and intent through mailboxes.
public final class SoftwareEmulationWorker: @unchecked Sendable {
    public struct Configuration: Sendable {
        public enum IPadCoreTarget: String, Sendable {
            case device = "iphoneos"
            case simulator = "iphonesimulator"
        }

        public let id: UUID
        public let platform: ROMPlatform
        public let core: URL
        public let rom: URL
        public let saveFolder: URL
        public let dsImagesFolder: URL?
        public let contentID: String
        public let coreBuildID: String
        public let iPadCoreTarget: IPadCoreTarget?

        public init(id: UUID, platform: ROMPlatform, core: URL, rom: URL, saveFolder: URL,
                    dsImagesFolder: URL? = nil, contentID: String, coreBuildID: String,
                    iPadCoreTarget: IPadCoreTarget? = nil) {
            self.id = id
            self.platform = platform
            self.core = core
            self.rom = rom
            self.saveFolder = saveFolder
            self.dsImagesFolder = dsImagesFolder
            self.contentID = contentID
            self.coreBuildID = coreBuildID
            self.iPadCoreTarget = iPadCoreTarget
        }
    }

    public struct LoadedGame: Sendable {
        public let sampleRate: Double
        public let hasSaveState: Bool
        public let supportsCheats: Bool
        public let cheats: [EmulationCheat]
        public let performance: EmulationPerformance?
    }

    public struct Frame: Sendable {
        public let sessionID: UUID
        public let sequence: UInt64
        let platform: ROMPlatform
        public let raster: SoftwareDisplayRaster?
        let preview: CGImage?
        let copiedBytes: Int
        public let stateRevision: UInt64
        /// A forced preview after loading a state does not belong to continuous playback.
        public internal(set) var playbackGeneration: UUID? = nil
        public internal(set) var publishedAt: UInt64? = nil

        /// CoreGraphics fallback and decoded save previews. Metal playback uses `raster` directly.
        public var image: CGImage? { preview ?? raster?.image }
        public var width: Int { raster?.width ?? preview?.width ?? 0 }
        public var height: Int { raster?.height ?? preview?.height ?? 0 }
        public var dsScreenBounds: (top: CGRect, touch: CGRect)? {
            platform == .nds ? RetroMedia.stackedDSBounds(width: width, height: height) : nil
        }
    }

    public struct LoadedQuickSave: Sendable {
        public let stateRevision: UInt64
        public let preview: Frame?
    }

    public struct Issue: Sendable {
        public enum Reason: Sendable {
            case core(SoftwareEmulationError)
            case battery(String)
        }

        public enum Detail: Sendable {
            case core(SoftwareEmulationError)
            case battery(BatterySaveStore.WriteFailure)
        }

        public let sessionID: UUID
        public let detail: Detail

        public var reason: Reason {
            switch detail {
            case .core(let error): return .core(error)
            case .battery(let error): return .battery(error.cause.localizedDescription)
            }
        }
    }

    /// A slow presentation consumer sees the latest frame instead of accumulating copies.
    public let frames: AsyncStream<Frame>
    public let issues: AsyncStream<Issue>
    private let frameSink: AsyncStream<Frame>.Continuation
    private let issueSink: AsyncStream<Issue>.Continuation
    private let thread = EmulationThread.shared
    private let timerQueue = DispatchQueue(label: "HandheldStudio.software-frame-timer", qos: .userInteractive)
    private let inputLock = NSLock()
    private let audio: AudioOutput
    private let didRunFrame: (@Sendable () -> Void)?
    private var latestInput = EmulationInput()
    private let playback = ContinuousFrameScheduler(Playback())

    private struct Playback: Sendable {
        var sessionID: UUID?
        var generation: UUID?
        var pendingCloses = 0
        var coreFailed = false
    }

    // Emulation-thread isolated. Never hand the session or its borrowed data to callers.
    private var session: SoftwareEmulationSession?
    private var timer: DispatchSourceTimer?
    private var batteryCadence = BatteryCheckpointCadence()
    private var performance: EmulationPerformance?
    private var previousFrameStart: UInt64?
    private var lastPublishedPlaybackGeneration: UUID?

    public convenience init(audio: AudioOutput) {
        self.init(audio: audio, didRunFrame: nil)
    }

    init(audio: AudioOutput, didRunFrame: (@Sendable () -> Void)?) {
        self.audio = audio
        self.didRunFrame = didRunFrame
        (frames, frameSink) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        (issues, issueSink) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(8))
    }

    deinit {
        thread.sync { [self] in
            guard let session else { return }
            freeze()
            _ = flushBattery(session)
            releaseSession(session)
        }
        frameSink.finish()
        issueSink.finish()
    }

    public func open(_ configuration: Configuration) async throws -> LoadedGame {
        try await thread.command { [self] in
            guard session == nil else { throw SoftwareEmulationError.alreadyRunning }
            let opened = try SoftwareEmulationSession(configuration)
            setInput(EmulationInput())
            session = opened
            batteryCadence.restart()
            performance = EmulationPerformance.configured()
            audio.resetPerformanceCounters()
            playback.withState { $0 = Playback(sessionID: configuration.id) }
            return LoadedGame(sampleRate: opened.sampleRate, hasSaveState: opened.hasSaveState,
                              supportsCheats: opened.supportsCheats, cheats: opened.cheats,
                              performance: performance)
        }
    }

    public func setInput(_ input: EmulationInput) {
        inputLock.withLock { latestInput = input }
    }

    @discardableResult
    public func resume(_ id: UUID, unlessFaulted: Bool = false) -> UUID? {
        playback.withState { state in
            guard state.sessionID == id, state.pendingCloses == 0, !unlessFaulted || !state.coreFailed else { return nil }
            if let generation = state.generation { return generation }
            let generation = UUID()
            state.coreFailed = false
            state.generation = generation
            thread.enqueue { [self] in startRunning(id, generation: generation) }
            return generation
        }
    }

    public func pause(_ id: UUID) {
        playback.withState { state in
            guard state.sessionID == id, state.pendingCloses == 0 else { return }
            state.generation = nil
            thread.enqueue { [self] in
                guard let session, session.id == id else { return }
                stopRunning(session)
            }
        }
    }

    /// Wait for writes queued by pause, or flush a paused session before the app goes to sleep.
    public func checkpoint(_ id: UUID) async {
        await withCheckedContinuation { work in
            thread.enqueue { [self] in
                if let session, session.id == id { checkpointBattery(session) }
                work.resume()
            }
        }
    }

    public func close(_ id: UUID) async -> String? {
        let failure = await closeWithBatteryFailure(id)
        return failure?.cause.localizedDescription
    }

    /// Retire playback before flushing. On failure the caller can resume or retry the same session.
    public func closeWithBatteryFailure(_ id: UUID) async -> BatterySaveStore.WriteFailure? {
        await withCheckedContinuation { work in
            playback.withState { state in
                guard state.sessionID == id else {
                    work.resume(returning: nil)
                    return
                }
                state.generation = nil
                state.pendingCloses += 1
                thread.enqueue { [self] in
                    guard let session, session.id == id else {
                        work.resume(returning: nil)
                        return
                    }
                    freeze()
                    if let failure = flushBattery(session) {
                        playback.withState { $0.pendingCloses -= 1 }
                        work.resume(returning: failure)
                    } else {
                        releaseSession(session)
                        work.resume(returning: nil)
                    }
                }
            }
        }
    }

    public func saveState(_ id: UUID) async throws {
        try await thread.command { [self] in
            let start = performance.map { _ in DispatchTime.now().uptimeNanoseconds }
            defer { if let start { performance?.record(.snapshot, since: start) } }
            try currentSession(id).writeState()
        }
    }

    @discardableResult
    public func loadState(_ id: UUID) async throws -> LoadedQuickSave {
        try await thread.command { [self] in
            let session = try currentSession(id)
            let start = performance.map { _ in DispatchTime.now().uptimeNanoseconds }
            let preview = try session.readState()
            if let start { performance?.record(.snapshot, since: start) }
            audio.clear()
            lastPublishedPlaybackGeneration = nil
            if let preview {
                performance?.notePresentationCopy(bytes: preview.copiedBytes)
                publish(preview, generation: nil)
            }
            return LoadedQuickSave(stateRevision: session.stateRevision, preview: preview)
        }
    }

    public func addCheat(_ id: UUID, title: String, code: String) async throws -> [EmulationCheat] {
        try await thread.command { [self] in
            let session = try currentSession(id)
            try session.addCheat(title: title, code: code)
            return session.cheats
        }
    }

    public func setCheat(_ id: UUID, cheat: UUID, enabled: Bool) async throws -> [EmulationCheat] {
        try await thread.command { [self] in
            let session = try currentSession(id)
            try session.setCheat(id: cheat, enabled: enabled)
            return session.cheats
        }
    }

    public func removeCheat(_ id: UUID, cheat: UUID) async throws -> [EmulationCheat] {
        try await thread.command { [self] in
            let session = try currentSession(id)
            try session.removeCheat(id: cheat)
            return session.cheats
        }
    }

    private func currentSession(_ id: UUID) throws -> SoftwareEmulationSession {
        guard let session, session.id == id else { throw SoftwareEmulationError.inactive }
        return session
    }

    private func startRunning(_ id: UUID, generation: UUID) {
        guard let session, session.id == id, timer == nil, isCurrentPlayback(generation) else { return }
        audio.clear()
        let next = EmulationFrameTimer.make(fps: session.framesPerSecond, on: timerQueue)
        next.setEventHandler { [weak self] in self?.scheduleFrame(id, generation: generation) }
        timer = next
        next.resume()
    }

    private func scheduleFrame(_ id: UUID, generation: UUID) {
        playback.enqueue({ $0.generation == generation ? generation : nil }) { [weak self] current in
            self?.step(id, generation: current)
        }
    }

    private func isCurrentPlayback(_ generation: UUID) -> Bool {
        playback.withState { $0.generation == generation }
    }

    private func step(_ id: UUID, generation: UUID) {
        guard let session, session.id == id, timer != nil, isCurrentPlayback(generation) else { return }
        let input = inputLock.withLock { latestInput }
        do {
            if let performance {
                let start = DispatchTime.now().uptimeNanoseconds
                if let previousFrameStart { performance.record(.frameInterval, nanoseconds: start - previousFrameStart) }
                previousFrameStart = start
            }
            try session.run(input: input, performance: performance)
        } catch {
            reportFailure(error, in: session)
            return
        }
        didRunFrame?()
        let audioFrames = playback.withState {
            $0.generation == generation ? session.deliverAudio(to: audio) : nil
        }
        guard let audioFrames else { return }
        performance?.noteCoreAudio(frames: audioFrames)
        publishFrame(session, generation: generation)
        if batteryCadence.isDue() {
            checkpointBattery(session)
        }
    }

    private func reportFailure(_ error: SoftwareEmulationError, in session: SoftwareEmulationSession) {
        playback.withState { state in
            guard state.sessionID == session.id else { return }
            state.generation = nil
            state.coreFailed = true
        }
        stopRunning(session)
        issueSink.yield(.init(sessionID: session.id, detail: .core(error)))
    }

    private func publishFrame(_ session: SoftwareEmulationSession, generation: UUID) {
        // The former generation may have acquired these pixels without reaching the display.
        guard let frame = session.frame(force: generation != lastPublishedPlaybackGeneration) else { return }
        publish(frame, generation: generation)
    }

    private func publish(_ frame: Frame, generation: UUID?) {
        var delivery = frame
        delivery.playbackGeneration = generation
        if performance != nil { delivery.publishedAt = DispatchTime.now().uptimeNanoseconds }
        playback.withState { state in
            guard state.sessionID == frame.sessionID, generation == nil || state.generation == generation else { return }
            frameSink.yield(delivery)
            lastPublishedPlaybackGeneration = generation
        }
    }

    private func checkpointBattery(_ session: SoftwareEmulationSession) {
        if let error = flushBattery(session) {
            issueSink.yield(.init(sessionID: session.id, detail: .battery(error)))
        }
    }

    private func flushBattery(_ session: SoftwareEmulationSession) -> BatterySaveStore.WriteFailure? {
        let now = DispatchTime.now()
        batteryCadence.restart(at: now)
        let start = performance.map { _ in now.uptimeNanoseconds }
        defer { if let start { performance?.record(.saveIO, since: start) } }
        return session.checkpointBattery()
    }

    private func stopRunning(_ session: SoftwareEmulationSession) {
        freeze()
        checkpointBattery(session)
    }

    private func freeze() {
        timer?.cancel()
        timer = nil
        previousFrameStart = nil
        audio.clear()
    }

    private func releaseSession(_ session: SoftwareEmulationSession) {
        playback.withState { state in
            if state.sessionID == session.id { state = Playback() }
        }
        do {
            try performance?.writeReport(source: "software-worker-\(session.platform.rawValue)",
                                         targetFPS: session.framesPerSecond, audio: audio.performanceCounters)
        } catch {
            NSLog("Handheld Studio performance report: %@", error.localizedDescription)
        }
        performance = nil
        session.close()
        self.session = nil
    }
}
