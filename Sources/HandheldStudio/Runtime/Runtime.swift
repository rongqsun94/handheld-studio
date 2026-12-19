import AppKit
import Combine
import Foundation
import ModernPlatforms
import RetroBridge
import ROMCatalog
import StudioCoreSupport

struct CableLinkRequest {
    let opponent: Game
    let firstSave: URL?
    let secondSave: URL?
    var infraredOnly = false
    var wirelessAdapter = false
    var eReader = false
}

@MainActor
final class Runtime: ObservableObject {
    @Published private(set) var game: Game?
    @Published private(set) var linkedGame: Game?
    @Published private(set) var linkedByInfrared = false
    @Published private(set) var linkedByGBAWireless = false
    @Published private(set) var linkedEReader = false
    @Published private(set) var paused = false
    @Published private(set) var speed = 1
    @Published private(set) var gameBoyModel = GameBoyModel.automatic
    var rewinding: Bool { playback.isRewinding }
    var rewindStepInProgress: Bool { playback.rewindStepInProgress }
    @Published private(set) var slots: [SnapshotSlot] = []
    @Published private(set) var alternateThreeDSSlots: [SnapshotSlot] = []
    var isSnapshotOperationInProgress: Bool { snapshots.operationID != nil }
    var isOpeningGame: Bool { lifecycle.isOpening }
    var isRetiringGame: Bool { lifecycle.isRetiring }
    private var coreTransitionID: UUID? { lifecycle.coreOperationID }
    var isGameTransitionInProgress: Bool { lifecycle.phase != .idle }
    var historyAvailable: Bool { playback.historyAvailable }
    @Published private(set) var framesPerSecond = 0
    @Published private(set) var supportsSnapshots = false
    @Published private(set) var dsResolution = DSResolution.native
    @Published private(set) var dsNetworkDNS: DSNetworkDNS?
    @Published private(set) var threeDSResolution = AzaharVulkanResolution.native
    @Published private(set) var threeDSTexturePackActive = false
    var directMetalEnabled: Bool { video.directMetalEnabled }
    var softwareMetalEnabled: Bool { video.softwareMetalEnabled }
    @Published private(set) var cheats: [GameCheat] = []
    @Published private(set) var threeDSStereo = ThreeDSStereoSettings()
    @Published private(set) var pocketWalkerAttached = false
    @Published private(set) var volume: Double
    @Published var muted = false {
        didSet {
            applyAudioVolume()
            if muted {
                captureSpeakerEpoch &+= 1
                audio.clear()
            }
        }
    }
    @Published var status: String?
    let video = MacVideoPresentation()
    let paths: StudioPaths
    var microphoneClipName: String? { microphone.clipName }
    var microphoneClipLoading: Bool { microphoneClipSessionID != nil && microphoneClipSessionID == session?.id }
    var microphoneActive: Bool { microphone.isPressed }
    var dsLiveMicrophoneStarting: Bool { microphone.isStartingLive }
    var dsLiveMicrophoneActive: Bool { microphone.isLive }
    var threeDSCameraImage: ThreeDSCameraImage? { threeDSCamera.image }
    var threeDSLiveCameraStarting: Bool { threeDSCamera.isStarting }
    var threeDSLiveCameraActive: Bool { threeDSCamera.isActive }
    var threeDSLiveCameraError: String? { threeDSCamera.error }
    var threeDSCameraPreview: ThreeDSCameraPreview { threeDSCamera.preview }
    var threeDSAim: CGPoint { inputRouter.aim }
    var threeDSInverted: Bool { inputRouter.inverted }
    var gameBoyPrinterConnected: Bool { gameBoyPrinter.isConnected }
    var gameBoyPrints: [GameBoyPrint] { gameBoyPrinter.pages }
    var recordingState: RecordingState { capture.state }
    var recordingFormat: RecordingFormat { capture.format }
    var recordingError: String? { capture.errorMessage }
    var inputReplayMode: InputReplayMode { replaySession.mode }
    var inputReplayFrame: Int { replaySession.frame }
    var inputReplayFrameCount: Int { replaySession.frameCount }

    private static let volumePreference = "gameAudioVolume"
    var supportsRewind: Bool { supportsSnapshots && game?.platform != .threeDS && inputReplayMode == .idle }
    private var rewindInterval: Int? { supportsRewind ? RewindHistory.samplingInterval(for: game?.platform) : nil }
    var supportsCheats: Bool { cheatFile != nil && session?.metadata.supportsCheats == true }
    var supportsMicrophone: Bool { (session?.metadata.microphoneRate ?? 0) != 0 }
    var supportsThreeDSCamera: Bool { session?.metadata.supportsThreeDSCamera == true }
    var supportsThreeDSStereo: Bool { session?.metadata.supportsThreeDSStereo == true }
    var supportsThreeDSMotion: Bool { session?.metadata.supportsThreeDSMotion == true }
    var supportsGameBoyPrinter: Bool { session?.metadata.supportsGameBoyPrinter == true }
    private(set) var supportsMBC3BatteryExchange = false
    var supportsInputReplay: Bool {
        supportsSnapshots && linkedGame == nil && game?.slot2 == nil &&
            [.gb, .gbc, .gba, .ds].contains(game?.platform)
    }
    var frameStepInProgress: Bool { playback.stepInProgress }
    var canAdvanceOneFrame: Bool {
        supportsInputReplay && paused && inputReplayMode != .finished && !frameStepInProgress &&
            !rewinding && !rewindStepInProgress && !isGameTransitionInProgress && !isSnapshotOperationInProgress
    }
    var currentSaveDirectory: URL? { cartridgeSaves.targets.first?.url.deletingLastPathComponent() }
    var eReaderPlayers: [Int] {
        session?.metadata.eReaderPlayers.filter { linkedGame != nil || $0 == 0 } ?? []
    }
    private(set) var dsLinkRole: Int?
    private(set) var dsLinkBatterySize = 0
    var canPause: Bool { dsLinkRole == nil && !pocketWalkerAttached }
    var canChangeSpeed: Bool { linkedGame == nil && canPause }

    private let lifecycle: MacSessionLifecycle
    private var session: MacCoreSession? { lifecycle.session }
    var snapshotSessionIdentity: UUID? { session?.id }
    private let playback = MacPlaybackScheduler()
    private let snapshots: MacSnapshotController
    private var playbackObservation: AnyCancellable?
    var completedCoreFrames: UInt64 { playback.completedCoreFrames }
    var hasContinuousFrameInFlight: Bool { playback.hasContinuousFrameInFlight }
    private let gameBoyPrinter = GameBoyPrinterController()
    private var printerObservation: AnyCancellable?
    private let audio = AudioOutput()
    private var performance: EmulationPerformance?
    private let preferences: UserDefaults
    private let threeDSPresentation: ThreeDSPresentationPreference
    private let capture = GameplayCaptureController()
    private var captureSpeakerEpoch: UInt64 = 0
    private var presentationEpoch: UInt64 = 0
    private var videoModeObservation: AnyCancellable?
    private var hasPendingFrame: Bool { playback.hasPendingFrame }
    var hasPendingCaptureFrame: Bool { playback.pendingPresentation?.records == true }
    var hasPendingPeripheralFrame: Bool { playback.pendingPresentation?.usesPeripherals == true }
    var hasPendingInputReplayFrame: Bool { playback.pendingPresentation?.replayInput != nil }
    private let replaySession = InputReplaySession()
    private var captureObservation: AnyCancellable?
    private let microphone = DSMicrophoneController()
    @Published private var microphoneClipSessionID: UUID?
    private let threeDSCamera = ThreeDSCameraController()
    private let inputRouter: MacInputRouter
    private var inputObservation: AnyCancellable?
    private var cheatFile: URL?
    var videoSequence: UInt64? { video.sequence }
    private var cartridgeSaves: MacBatterySession {
        get { lifecycle.cartridgeSaves }
        set { lifecycle.cartridgeSaves = newValue }
    }

    init(paths: StudioPaths, preferences: UserDefaults = .standard,
         threeDSPresentation: ThreeDSPresentationPreference = .processDefault, inputRouter: MacInputRouter? = nil) {
        self.paths = paths
        self.preferences = preferences
        self.threeDSPresentation = threeDSPresentation
        self.inputRouter = inputRouter ?? MacInputRouter()
        let lifecycle = MacSessionLifecycle()
        self.lifecycle = lifecycle
        snapshots = MacSnapshotController(lifecycle: lifecycle)
        let savedVolume = preferences.object(forKey: Self.volumePreference) as? Double ?? 1
        volume = savedVolume.isFinite ? min(max(savedVolume, 0), 1) : 1
        captureObservation = Publishers.Merge(capture.objectWillChange, replaySession.objectWillChange).sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        inputObservation = Publishers.Merge3(microphone.objectWillChange, self.inputRouter.objectWillChange,
                                             threeDSCamera.objectWillChange).sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        printerObservation = gameBoyPrinter.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        playbackObservation = Publishers.Merge3(playback.objectWillChange, snapshots.objectWillChange,
                                                lifecycle.objectWillChange).sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // Frame updates belong to the player surface. Only renderer mode changes affect the facade.
        videoModeObservation = video.$directMetalEnabled.dropFirst().sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        video.didFallBackToRaster = { [weak self] in _ = self?.refreshContinuousInput() }
        playback.clockReady = { [weak self] in self?.receiveContinuousFrames() }
        playback.workerReady = { [weak self] in self?.receiveWorkerFrame() }
        playback.poll = { [weak self] in self?.tick() }
        capture.didSave = { [weak self] format, url in
            let name = format == .gif ? "GIF" : "录像"
            self?.status = "\(name) 已保存到 \(url.lastPathComponent)"
        }
        applyAudioVolume()
    }

    func setVolume(_ value: Double) {
        guard value.isFinite else { return }
        let level = min(max(value, 0), 1)
        guard level != volume else { return }
        volume = level
        applyAudioVolume()
        preferences.set(level, forKey: Self.volumePreference)
    }

    private func applyAudioVolume() {
        audio.volume = muted ? 0 : Float(volume)
    }

    func openInBackground(_ game: Game, link: CableLinkRequest? = nil, printer: Bool = false,
                          dsLink: DSLinkPlayer? = nil, pocketWalker: PocketWalkerConnection? = nil) async throws {
        let launch = MacGameLaunch(game: game, paths: paths, link: link, printer: printer,
                                   dsLink: dsLink, pocketWalker: pocketWalker, retainedGBSaveLock: nil)
        try await lifecycle.openInBackground(launch, presentation: threeDSPresentation, retirement: retirement,
                                             requireSnapshotIdle: requireSnapshotIdle) { selection, prepared in
            installGame(launch, selection: selection, prepared: prepared)
        }
    }

    private var retirement: MacSessionLifecycle.Retirement {
        .init(replay: replaySession, performance: performance, quiesce: suspendPresentationForRetirement,
              receiveAcceptedFrames: {
                  self.receiveContinuousFrames()
                  self.receiveWorkerFrame()
                  self.receiveBatteryCheckpoint()
              }, recordingPicture: { self.video.frame?.full }, clearPresentation: { self.releaseDrainedSession() })
    }

    private func suspendPresentationForRetirement() {
        discardRequestedFrameStep()
        playback.cancelRewind()
        suspendContinuousFrames(discardingVideo: true)
        playback.cancelPendingPlayback()
        presentationEpoch &+= 1
        captureSpeakerEpoch &+= 1
        stopMicrophone()
        audio.clear()
    }

    private func installGame(_ launch: MacGameLaunch, selection: MacGameLaunch.Selection, prepared: MacGameLaunch.Prepared,
                             initiallyPaused: Bool = false, initialSpeed: Int = 1) {
        let game = launch.game
        let newSession = prepared.session
        lifecycle.install(prepared)
        performance = prepared.performance
        video.begin(platform: game.platform, performance: prepared.performance,
                    directMetal: prepared.bootFrame.metalEnabled, softwareMetal: prepared.prefersSoftwareMetal)
        audio.resetPerformanceCounters()
        gameBoyModel = selection.model
        dsNetworkDNS = prepared.networkDNS
        linkedGame = launch.link?.opponent
        linkedByInfrared = launch.link?.infraredOnly == true
        linkedByGBAWireless = launch.link?.wirelessAdapter == true
        linkedEReader = launch.link?.eReader == true
        gameBoyPrinter.beginSession(connected: launch.printer)
        dsLinkRole = launch.dsLink?.role
        dsResolution = selection.resolution
        threeDSResolution = prepared.threeDSResolution
        threeDSTexturePackActive = prepared.threeDSTexturePackActive
        pocketWalkerAttached = launch.pocketWalker != nil
        supportsMBC3BatteryExchange = prepared.supportsMBC3BatteryExchange
        self.game = game
        supportsSnapshots = prepared.supportsSnapshots
        let locations = SnapshotLocations(paths: paths, game: game, gameBoyModel: selection.model,
                                          updateID: selection.updateID, networkID: prepared.networkID)
        snapshots.setGame(.init(locations: locations, compatibility: prepared.compatibility, romID: prepared.romID,
                                 alternateROMs: prepared.alternateThreeDSROMIDs,
                                 allowsBackupSwitch: game.platform == .threeDS ? !selection.usesProgramOverrides : nil))
        replaySession.setGame(compatibility: prepared.compatibility, romID: prepared.romID,
                              systemID: prepared.replaySystemID, dsPaths: prepared.dsPaths)
        paused = initiallyPaused
        speed = initialSpeed
        status = prepared.status
        playback.resetTiming()
        framesPerSecond = 0
        cheatFile = prepared.cheatFile
        cheats = prepared.cheats
        slots = prepared.slots.map { $0.makeSlot() }
        alternateThreeDSSlots = prepared.alternateSlots.map { $0.makeSlot() }
        let rate = newSession.metadata.sampleRate
        if rate > 0 {
            do { try audio.start(sampleRate: rate) }
            catch { status = RuntimeAlerts.audioUnavailable(error) }
        }
        installInputMonitor()
        attachPlayback(to: newSession)
        let boot = prepared.bootFrame
        if let failure = boot.failure {
            handleCoreFailure(failure)
        } else {
            playback.noteManualFrames(1)
            if let image = boot.image { video.present(image) }
            if launch.printer {
                gameBoyPrinter.accept(boot.printStrips) { status = "无法显示打印图像。" }
            }
            if !muted && !paused {
                boot.samples.withUnsafeBufferPointer { samples in
                    guard let start = samples.baseAddress, !samples.isEmpty else { return }
                    performance?.noteCoreAudio(frames: samples.count / 2)
                    audio.enqueue(start, frames: samples.count / 2)
                }
            }
        }
        dsLinkBatterySize = prepared.dsLinkBatterySize ?? 0
        if !paused {
            playback.startContinuousIfEligible(forwardOptions(inputSnapshot()))
        }
        playback.startPolling(at: newSession.metadata.framesPerSecond)
    }

    func classicBatterySize(for game: Game) throws -> Int {
        guard !isGameTransitionInProgress, session == nil, game.platform.cable != nil, game.platform.core != nil else {
            throw StudioError("请先结束游戏，再采用联机存档。")
        }
        return try ClassicBatteryProbe.size(for: game, paths: paths)
    }

    func closeInBackground() async throws {
        try await lifecycle.closeInBackground(requireSnapshotIdle: requireSnapshotIdle, retirement: retirement)
    }

    private func flushForForcedTermination() throws {
        fencePlaybackFrames()
        stopDSLiveMicrophone()
        // The recording destination can fail independently of the game's battery save.
        try flushMemory()
        if inputReplayMode == .recording { try finishInputRecordingForSynchronousClose() }
        releaseDrainedSession(closingCore: true)?()
    }

    func finishForApplicationTermination() async throws {
        while isGameTransitionInProgress || isSnapshotOperationInProgress {
            try Task.checkCancellation()
            let settled = lifecycle.$phase.combineLatest(snapshots.$operationID)
                .first { phase, snapshot in phase == .idle && snapshot == nil }
            for await _ in settled.values {}
        }
        try await closeInBackground()
        await withCheckedContinuation { continuation in
            stopRecording { continuation.resume() }
        }
    }

    func terminate() {
        guard coreTransitionID == nil else { return }
        lifecycle.invalidateGameOperationAndWaitForNativeClose()
        threeDSCamera.abandonLiveCapture { pixels in
            if let session { queueCameraFrame(pixels, in: session) }
        }
        do { try flushForForcedTermination() }
        catch { NSLog("Handheld Studio save failed at exit: %@", error.localizedDescription) }
    }

    func reset() async throws {
        guard inputReplayMode == .idle, canChangeSpeed, let session else { return }
        let operation = try beginCoreTransition()
        defer { endCoreTransition(operation) }
        try await drainCoreTransitionFrames(in: session, operation: operation)
        stopMicrophone()
        setThreeDSAim(.zero)
        let cheatEntries = supportsCheats ? cheats : nil
        let error = try await session.command { MacCoreSession.resetGuest($0, cheats: cheatEntries) }
        try checkCoreTransition(operation, in: session)
        didResetCore(cheatError: error)
    }

    private func didResetCore(cheatError: String?) {
        if let cheatError { status = cheatError }
        audio.clear()
        clearHistory()
    }

    func togglePause() {
        guard !isRetiringGame, coreTransitionID == nil, !isSnapshotOperationInProgress,
              let session, game != nil, canPause, inputReplayMode != .finished else { return }
        paused.toggle()
        if paused {
            suspendContinuousFrames(discardingVideo: true)
            playback.cancelPendingPlayback()
            presentationEpoch &+= 1
            captureSpeakerEpoch &+= 1
            playback.endHeldRewind()
        } else {
            discardRequestedFrameStep()
        }
        inputRouter.releaseGameButtons()
        if supportsThreeDSMotion, let motion = inputRouter.setAim(.zero) {
            session.perform { _ = rb_set_3ds_motion($0, motion) }
        }
        stopMicrophone()
        audio.clear()
        if !paused {
            playback.startContinuousIfEligible(forwardOptions(inputSnapshot()))
        }
    }

    func setSpeed(_ value: Int) {
        guard coreTransitionID == nil, inputReplayMode == .idle, canChangeSpeed,
              [1, 2, 4].contains(value), speed != value else { return }
        speed = value
        captureSpeakerEpoch &+= 1
        if !refreshContinuousInput(clearingAudio: true) {
            suspendContinuousFrames()
            audio.clear()
        }
    }

    @discardableResult
    func requestRewindCheckpoint() -> Bool {
        guard !isRetiringGame, coreTransitionID == nil, !isSnapshotOperationInProgress, !frameStepInProgress,
              supportsRewind else { return false }
        return playback.requestRewindStep()
    }

    func setTouch(_ point: CGPoint?, size: CGSize) {
        inputRouter.setTouch(isSnapshotOperationInProgress ? nil : point, size: size, platform: game?.platform.romPlatform,
                             frameWidth: video.metalFrame?.width ?? video.frame?.width ?? 400,
                             frameHeight: video.metalFrame?.height ?? video.frame?.height ?? 480)
        refreshContinuousInput()
    }

    func releaseInput() {
        inputRouter.releaseControls()
        playback.endHeldRewind()
        setThreeDSAim(.zero)
        stopMicrophone(includingLive: false)
        refreshContinuousInput()
    }

    func setThreeDSAim(_ position: CGPoint) {
        guard supportsThreeDSMotion, let sample = inputRouter.setAim(position) else { return }
        applyThreeDSMotion(sample)
    }

    func setThreeDSInverted(_ inverted: Bool) {
        guard supportsThreeDSMotion, let sample = inputRouter.setInverted(inverted) else { return }
        applyThreeDSMotion(sample)
    }

    private func applyThreeDSMotion(_ sample: RB3DSMotion) {
        // The next accepted frame applies the latest motion without queuing an event per input change.
        guard let session, !hasPendingFrame else { return }
        if playback.isPlayingContinuously, !isSnapshotOperationInProgress { refreshContinuousInput() }
        else { session.perform { _ = rb_set_3ds_motion($0, sample) } }
    }

    func setThreeDSStereo(_ settings: ThreeDSStereoSettings) {
        guard !isGameTransitionInProgress, !isSnapshotOperationInProgress, game?.platform == .threeDS,
              let session, supportsThreeDSStereo, settings != threeDSStereo,
              (0...100).contains(settings.depth), settings.depth.isMultiple(of: 10) else { return }
        let mode = settings.mode.coreMode
        let depth = UInt32(settings.depth)
        session.perform { _ = rb_set_3ds_stereo($0, mode, depth) }
        inputRouter.releaseTouch()
        threeDSStereo = settings
    }

    func suspendInput(_ suspended: Bool) {
        inputRouter.isSuspended = suspended
        if suspended { releaseInput() }
    }

    func useMicrophoneClipInBackground(_ url: URL?, sessionID: UUID) async throws {
        guard let session, session.id == sessionID else { throw CancellationError() }
        try requireSnapshotIdle()
        guard inputReplayMode == .idle, supportsMicrophone, !microphoneClipLoading else { throw CancellationError() }
        microphoneClipSessionID = sessionID
        defer { if microphoneClipSessionID == sessionID { microphoneClipSessionID = nil } }

        let samples: [Int16]
        do {
            samples = if let url { try await MicrophoneClip.readInBackground(url, sampleRate: session.metadata.microphoneRate) } else { [] }
        } catch {
            guard self.session === session else { throw CancellationError() }
            throw error
        }
        guard self.session === session, inputReplayMode == .idle else { throw CancellationError() }

        let operation = try beginCoreTransition()
        defer { endCoreTransition(operation) }
        try await drainCoreTransitionFrames(in: session, operation: operation)
        let installed = try await session.command { DSMicrophoneController.installClip(samples, in: $0) }
        try checkCoreTransition(operation, in: session)
        guard installed else { throw StudioError("无法设置麦克风音频。") }
        microphone.didInstallClip(samples, name: url?.lastPathComponent, in: session)
    }

    func pulseMicrophone() {
        guard inputReplayMode == .idle, let session, supportsMicrophone, !paused, !rewinding, !inputRouter.isSuspended else { return }
        microphone.pulse(framesPerSecond: session.metadata.framesPerSecond)
    }

    func startDSLiveMicrophone(_ source: (any DSLiveMicrophone)? = nil) async throws {
        try requireSnapshotIdle()
        guard let session, game?.platform == .ds, supportsMicrophone,
              inputReplayMode == .idle, !paused, !rewinding, !inputRouter.isSuspended else { return }
        try await microphone.startLive(in: session, source: source) {
            status = nil
        }
    }

    func stopDSLiveMicrophone() {
        microphone.stopLive(in: session)
    }

    private func stopMicrophone(includingLive: Bool = true) {
        microphone.stop(in: session, includingLive: includingLive)
    }

    func saveSnapshot(_ slot: Int) async throws {
        try requireSnapshotIdle()
        guard inputReplayMode == .idle, supportsSnapshots, session != nil else {
            throw SoftwareEmulationError.saveUnsupported
        }
        try Task.checkCancellation()
        let stepping = playback.stepSubmitted
        let visibleOpenGLFrame = paused && !stepping && video.metalFrame?.isOpenGL == true ? video.metalFrame : nil
        let captureLiveFrame = !paused || video.metalFrame != nil || playback.hasPendingRewind || stepping
        let capture = MacSnapshotController.Capture(fallback: video.softwareFrameForCapture(),
                                                    visibleOpenGLFrame: visibleOpenGLFrame, readsLiveFrame: captureLiveFrame)
        try await snapshots.save(slot: slot, capture: capture, performance: performance, playback: snapshotPlayback) { preview in
            didSaveSnapshot(slot, preview: preview)
        }
    }

    func loadSnapshot(_ slot: Int, alternateThreeDSBackup: Bool = false) async throws {
        try requireSnapshotIdle()
        guard inputReplayMode == .idle, supportsSnapshots else {
            throw SnapshotRequestIssue.loadUnsupported
        }
        try await snapshots.load(slot: slot, alternateThreeDSBackup: alternateThreeDSBackup, performance: performance,
                                 playback: snapshotPlayback, beforeRestore: { stopMicrophone() }) { picture in
            receiveWorkerFrame()
            didLoadSnapshot(slot, picture: picture)
        }
    }

    private func didSaveSnapshot(_ slot: Int, preview: SnapshotStore.WrittenPreview) {
        if (1...3).contains(slot) {
            let thumbnail = preview.picture.map { NSImage(cgImage: $0, size: .zero) }
            let savedSlot = SnapshotSlot(id: slot, date: preview.date, preview: thumbnail)
            slots = (slots.filter { $0.id != slot } + [savedSlot]).sorted { $0.id < $1.id }
        }
        status = "已保存即时存档 \(slot)"
    }

    private func didLoadSnapshot(_ slot: Int, picture: CPUFrame?) {
        if let picture { video.presentRaster(picture) }
        audio.clear()
        clearHistory()
        status = "已读取即时存档 \(slot)"
    }

    private func requireSnapshotIdle() throws {
        guard !isRetiringGame, coreTransitionID == nil else { throw StudioError("正在切换游戏，请稍候。") }
        try snapshots.requireIdle()
    }

    private var snapshotPlayback: MacSnapshotController.PlaybackHooks {
        .init(suspend: suspendPlaybackForSnapshot, receiveAcceptedFrames: {
            self.receiveContinuousFrames()
            self.receiveWorkerFrame()
        }, clearAudio: audio.clear)
    }

    private func suspendPlaybackForSnapshot() {
        discardRequestedFrameStep()
        playback.cancelRewind()
        playback.suspendContinuousPlayback(always: true)
        captureSpeakerEpoch &+= 1
        audio.clear()
    }

    func exportSave(to url: URL, secondPlayer: Bool = false, includingGameBoyClock: Bool = false) async throws {
        guard !inputReplayMode.isPlayback, let session else {
            throw MacCartridgeSaveError.noExportableSave
        }
        let operation = try beginCoreTransition()
        defer { endCoreTransition(operation) }
        try await drainCoreTransitionFrames(in: session, operation: operation)
        let exchange = MacCartridgeSaveExchange(lifecycle: lifecycle, session: session, operationID: operation)
        try await exchange.export(to: url, playerMemoryID: secondPlayer ? 3 : 0,
                                  includesMBC3: includingGameBoyClock && supportsMBC3BatteryExchange)
    }

    func setThreeDSCameraImageInBackground(sessionID: UUID,
                                          prepare: @escaping @Sendable () throws -> ThreeDSCameraImage?) async throws {
        guard let session, session.id == sessionID else { throw CancellationError() }
        try requireSnapshotIdle()
        guard supportsThreeDSCamera else { throw StudioError("当前游戏会话无法使用 3DS 相机。") }
        try await threeDSCamera.setImageInBackground(prepare: prepare, sessionIsCurrent: { self.session === session }) {
            pixels, lifetime, startup in
            try self.requireSnapshotIdle()
            try await self.updateThreeDSCameraInBackground(in: session, pixels: pixels, lifetime: lifetime, startup: startup)
        }
    }

    func startThreeDSLiveCamera(_ source: (any ThreeDSLiveCamera)? = nil, sessionID: UUID) async throws {
        guard let session, session.id == sessionID else { throw CancellationError() }
        try requireSnapshotIdle()
        guard supportsThreeDSCamera else { throw StudioError("当前游戏会话无法使用 3DS 相机。") }
        try await threeDSCamera.start(source, sessionIsCurrent: { self.session === session }) { pixels, lifetime, startup in
            try await self.updateThreeDSCameraInBackground(in: session, pixels: pixels, lifetime: lifetime, startup: startup)
        }
    }

    func stopThreeDSLiveCameraInBackground(sessionID: UUID) async throws {
        guard let session, session.id == sessionID else { throw CancellationError() }
        try await threeDSCamera.stopInBackground(sessionIsCurrent: { self.session === session }) { pixels, lifetime, startup in
            try await self.updateThreeDSCameraInBackground(in: session, pixels: pixels, lifetime: lifetime, startup: startup)
        }
    }

    private func updateThreeDSCameraInBackground(in session: MacCoreSession, pixels: Data?,
                                                 lifetime: MacFrameWorker.Cancellation,
                                                 startup: MacFrameWorker.Cancellation?) async throws {
        guard self.session === session else { throw CancellationError() }
        try await session.command { core in
            guard !lifetime.isCancelled, startup?.isCancelled != true else { throw CancellationError() }
            guard ThreeDSCameraController.writeGuestFrame(pixels, to: core) else {
                throw StudioError("无法更新 3DS 相机画面。")
            }
        }
    }

    private func queueCameraFrame(_ pixels: Data?, in session: MacCoreSession) {
        session.perform { _ = ThreeDSCameraController.writeGuestFrame(pixels, to: $0) }
    }

    private func nextCameraUpload(in session: MacCoreSession) -> MacPlaybackScheduler.CameraUpload? {
        guard let captureID = threeDSCamera.activeCaptureID else { return nil }
        do {
            guard let frame = try threeDSCamera.nextFrame() else { return nil }
            return .init(captureID: captureID, frame: frame)
        } catch {
            threeDSCamera.reportFailure(error) { queueCameraFrame(nil, in: session) }
            status = error.localizedDescription
            return nil
        }
    }

    func pendingEReaderCards(player: Int) -> Int {
        session?.metadata.pendingEReaderCards(player: player) ?? -1
    }

    func queueEReaderCards(_ cards: [EReaderCard], player: Int, sessionID: UUID) async throws {
        guard let session, session.id == sessionID, !isGameTransitionInProgress else { throw CancellationError() }
        guard let port = UInt32(exactly: player), !cards.isEmpty else { return }
        try Task.checkCancellation()
        let strips = cards.map(\.bytes)
        let failure = try await session.command { core -> StudioError? in
            let pending = Int(rb_ereader_pending(core, port))
            guard pending >= 0 else { return StudioError("这个窗口没有可用的 e-Reader。") }
            let available = EReaderCard.capacity - pending
            guard strips.count <= available else {
                return StudioError("读卡器队列剩余 \(available) 条，要继续加入，请先扫描一部分。")
            }
            let sizes = strips.map(\.count)
            let bytes = strips.reduce(into: Data()) { $0.append($1) }
            let queued = bytes.withUnsafeBytes { buffer in
                rb_ereader_queue(core, port, buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count,
                                 sizes, sizes.count)
            }
            return queued ? nil : StudioError("无法将点码加入 e-Reader。")
        }
        guard self.session === session, !isGameTransitionInProgress else { throw CancellationError() }
        if let failure { throw failure }
        status = "已加入 \(cards.count) 条点码。请在 e-Reader 界面开始扫描。"
    }

    func importSave(from url: URL, pausedAfterTransition: Bool? = nil) async throws {
        guard inputReplayMode == .idle, canChangeSpeed, let session, let game else { return }
        let operation = try beginCoreTransition()
        defer { endCoreTransition(operation) }
        try await drainCoreTransitionFrames(in: session, operation: operation)
        let exchange = MacCartridgeSaveExchange(lifecycle: lifecycle, session: session, operationID: operation)
        let prepared = try await exchange.prepareImport(from: url, platform: game.platform,
                                                        supportsMBC3: supportsMBC3BatteryExchange, performance: performance)
        switch prepared.source {
        case .gameBoy(let battery, let clock):
            try await reopenGameBoy(with: battery, clock: clock, target: prepared.target, game: game, exchange: exchange,
                                    pausedAfterTransition: pausedAfterTransition)
            status = RuntimeAlerts.gameBoySaveImported(includesClock: clock != nil)
        case .cartridge(let cartridge):
            let reset = try await exchange.install(cartridge, from: prepared) {
                stopMicrophone()
                setThreeDSAim(.zero)
                return supportsCheats ? cheats : nil
            }
            didResetCore(cheatError: reset.cheatError)
            guard !reset.requiresRestart else {
                throw MacCartridgeSaveError.restartToReadImportedSave
            }
            status = RuntimeAlerts.cartridgeSaveImported()
            if let pausedAfterTransition { paused = pausedAfterTransition }
        }
    }

    private func reopenGameBoy(with battery: Data, clock: Data?, target: URL, game: Game,
                               exchange: MacCartridgeSaveExchange, pausedAfterTransition: Bool?) async throws {
        let previousPause = paused
        let previousSpeed = speed
        do {
            try await exchange.reopenGameBoy(with: battery, clock: clock, target: target, game: game, paths: paths,
                                             allowMetal: threeDSPresentation == .automatic,
                                             retirePresentation: { self.releaseDrainedSession() }) { launch, selection, prepared, imported in
                let startPaused = imported ? pausedAfterTransition ?? previousPause : previousPause
                installGame(launch, selection: selection, prepared: prepared, initiallyPaused: startPaused,
                            initialSpeed: previousSpeed)
            }
        } catch {
            if paused != previousPause { paused = previousPause }
            if speed != previousSpeed { speed = previousSpeed }
            throw error
        }
    }

    func screenshot(to url: URL, sessionID: UUID) async throws {
        guard let session, session.id == sessionID else { throw CancellationError() }
        try requireSnapshotIdle()
        guard let frame = video.frameForCapture() else { throw GameplayCaptureIssue.noVisibleFrame }
        try await capture.writeScreenshot(frame, in: session, to: url) {
            guard self.session === session else { throw CancellationError() }
        }
    }

    func setGameBoyPrinterConnectedInBackground(_ connected: Bool, sessionID: UUID) async throws {
        guard let session, session.id == sessionID, inputReplayMode == .idle else { throw CancellationError() }
        guard session.metadata.supportsGameBoyPrinter else { throw StudioError("这个游戏会话无法连接打印机。") }
        guard connected != gameBoyPrinter.isConnected else { return }

        let operation = try beginCoreTransition()
        defer { endCoreTransition(operation) }
        try await drainCoreTransitionFrames(in: session, operation: operation)
        let succeeded = try await session.command { rb_set_game_boy_printer($0, connected) }
        try checkCoreTransition(operation, in: session)
        try gameBoyPrinter.completeConnectionChange(connected, succeeded: succeeded)
    }

    func exportGameBoyPrint(_ print: GameBoyPrint, to url: URL) throws {
        try print.writePNG(to: url)
    }

    func saveCheats(_ updated: [GameCheat], sessionID: UUID) async throws {
        guard session?.id == sessionID else { throw CancellationError() }
        let (session, transaction) = try activeCheatTransaction()
        let operation = try beginCoreTransition()
        defer { endCoreTransition(operation) }
        try await drainCoreTransitionFrames(in: session, operation: operation)
        let entries: [GameCheat]?
        do {
            entries = try await session.command { try transaction.save(updated, in: $0) }
        } catch {
            try checkCoreTransition(operation, in: session)
            throw reportCheatTransactionFailure(error)
        }
        try checkCoreTransition(operation, in: session)
        didSaveCheats(entries)
    }

    private func activeCheatTransaction() throws -> (MacCoreSession, MacCheatTransaction) {
        guard inputReplayMode == .idle, let session, let cheatFile, supportsCheats else {
            throw StudioError("当前游戏模式无法使用作弊码。")
        }
        return (session, MacCheatTransaction(destination: cheatFile, previous: cheats))
    }

    private func didSaveCheats(_ entries: [GameCheat]?) {
        guard let entries else { return }
        cheats = entries
        clearHistory()
    }

    private func reportCheatTransactionFailure(_ error: any Error) -> any Error {
        if let failure = error as? EmulationCheatList.RollbackFailure {
            status = RuntimeAlerts.cheatRollbackMessage(for: failure.rollback)
        }
        return error
    }

    func startRecording(to url: URL, sessionID: UUID) async throws {
        try await startCapture(.mp4, to: url, sessionID: sessionID)
    }

    func startGIFRecording(to url: URL, sessionID: UUID) async throws {
        try await startCapture(.gif, to: url, sessionID: sessionID)
    }

    private func startCapture(_ format: RecordingFormat, to url: URL, sessionID: UUID) async throws {
        guard let session, session.id == sessionID else { throw CancellationError() }
        try requireRecordingIdle()
        guard let frame = video.frameForCapture() else { throw GameplayCaptureIssue.noVisibleFrame }
        let operation = try beginCoreTransition()
        defer { endCoreTransition(operation) }
        try await drainCoreTransitionFrames(in: session, operation: operation)
        try await capture.startRecording(format, to: url, frame: frame, in: session, video: video,
                                         checkSession: { try checkCoreTransition(operation, in: session) },
                                         isSessionCurrent: { self.session === session })
    }

    private func requireRecordingIdle() throws {
        guard inputReplayMode == .idle else { throw GameplayCaptureIssue.recordingUnavailableDuringReplay }
        guard recordingState == .idle else { throw GameplayCaptureIssue.recordingInProgress }
    }

    func stopRecording(whenFinished: (() -> Void)? = nil) {
        let accepted = hasPendingCaptureFrame
        capture.stop(afterAcceptedFrame: accepted, whenFinished: whenFinished)
        if accepted { receiveWorkerFrame() }
        capture.restoreMetalDeliveryIfIdle(in: session, video: video)
    }

    func startInputRecordingInBackground(to url: URL, pausedAfterTransition: Bool? = nil) async throws {
        let session = try idleInputReplaySession()
        let source = try replaySession.recordingSource(cheats: cheats, memoryIDs: cartridgeSaves.targets.map(\.id),
                                                      usesDS: game?.platform == .ds, suspendMetal: directMetalEnabled)
        let operation = try beginCoreTransition()
        defer { endCoreTransition(operation) }
        try await replaySession.startRecordingInBackground(
            source, to: url, previousSpeed: speed, transition: replayTransition(operation, in: session)
        ) {
            prepareInputReplay()
            if let pausedAfterTransition { paused = pausedAfterTransition }
        }
        status = nil
    }

    private func finishInputRecordingForSynchronousClose() throws {
        if let result = try replaySession.finishRecordingForSynchronousClose(in: session, video: video) {
            didStopInputRecording(result)
        }
    }

    func stopInputRecordingInBackground() async throws {
        guard inputReplayMode == .recording, let session else { return }
        let operation = try beginCoreTransition()
        defer { endCoreTransition(operation) }
        let hostClock = game?.platform == .ds ? game?.dsClock == .mac : nil
        if let result = try await replaySession.stopRecordingInBackground(
            transition: replayTransition(operation, in: session), dsHostClock: hostClock
        ) {
            didStopInputRecording(result)
        }
    }

    private func didStopInputRecording(_ result: InputReplaySession.SavedRecording) {
        status = result.url.map { "回放已保存到 \($0.lastPathComponent)" } ?? "还没有录到游戏输入。"
        speed = result.previousSpeed
        releaseInput()
        audio.clear()
    }

    func playInputReplayInBackground(from url: URL, pausedAfterTransition: Bool? = nil) async throws {
        let session = try idleInputReplaySession()
        let identity = try replaySession.identity(cheats: cheats)
        let operation = try beginCoreTransition()
        defer { endCoreTransition(operation) }
        let pausedOnReturn = pausedAfterTransition ?? paused
        try await replaySession.startPlaybackInBackground(
            identity, from: url, paused: pausedOnReturn, speed: speed, game: game, cheats: cheats,
            transition: replayTransition(operation, in: session)
        ) {
            prepareInputReplay()
            paused = pausedOnReturn
        }
        status = nil
    }

    func stopInputReplayInBackground() async throws {
        guard inputReplayMode.isPlayback, let session else { return }
        let operation = try beginCoreTransition()
        defer { endCoreTransition(operation) }
        try await replaySession.stopPlaybackInBackground(game: game, cheats: cheats,
                                                         transition: replayTransition(operation, in: session)) { checkpoint in
            prepareInputReplay()
            speed = checkpoint.speed
            paused = checkpoint.paused
        }
        status = "已返回原来的游戏进度。"
    }

    private func replayTransition(_ operation: UUID, in session: MacCoreSession) -> InputReplaySession.CoreTransition {
        .init(session: session, lifecycle: lifecycle, operationID: operation, video: video, microphone: microphone,
              drainFrames: { try await self.drainCoreTransitionFrames(in: session, operation: operation) },
              detachCore: { self.detachDrainedCore() }, attachPlayback: attachPlayback(to:),
              clearGame: { _ = self.releaseDrainedSession() })
    }

    private func beginCoreTransition() throws -> UUID {
        try Task.checkCancellation()
        try requireSnapshotIdle()
        let operation = try lifecycle.beginCoreOperation()
        discardRequestedFrameStep()
        playback.cancelRewind()
        suspendContinuousFrames()
        captureSpeakerEpoch &+= 1
        audio.clear()
        return operation
    }

    private func endCoreTransition(_ operation: UUID) {
        guard lifecycle.finishCoreOperation(operation) else { return }
        audio.clear()
    }

    private func checkCoreTransition(_ operation: UUID, in session: MacCoreSession) throws {
        try lifecycle.checkCoreOperation(operation, in: session)
    }

    private func drainCoreTransitionFrames(in session: MacCoreSession, operation: UUID) async throws {
        try await session.command { _ in () }
        try checkCoreTransition(operation, in: session)
        receiveContinuousFrames()
        receiveWorkerFrame()
        receiveBatteryCheckpoint()
        try Task.checkCancellation()
    }

    @discardableResult
    func requestFrameStep(input: InputReplay.Frame? = nil) -> Bool {
        guard canAdvanceOneFrame, let session else { return false }
        playback.requestStep(inputSnapshot(overriding: input))
        if !hasPendingFrame { submitRequestedFrameStep(in: session) }
        return true
    }

    private func submitRequestedFrameStep(in session: MacCoreSession) {
        guard let controls = playback.requestedStep, playback.readyForManualFrames() else { return }
        let isReplay = inputReplayMode != .idle
        let replayInput = isReplay ? inputForNextFrame(or: InputReplay.Frame(controls.primary)) : nil
        guard !isReplay || replayInput != nil else {
            playback.finishStep()
            return
        }
        playback.markStepSubmitted()
        submitFrames(in: session, controls: controls, count: 1, camera: nil, replayInput: replayInput, stepping: true)
    }

    private func discardRequestedFrameStep() {
        playback.discardRequestedStep()
    }

    /// Deterministic callers can wait for the same worker command used by the pause toolbar.
    func advanceOneFrame(input: InputReplay.Frame? = nil) {
        guard canAdvanceOneFrame else { return }
        fencePlaybackFrames()
        if requestFrameStep(input: input) { drainAcceptedFrame() }
    }

    private func idleInputReplaySession() throws -> MacCoreSession {
        try requireSnapshotIdle()
        guard let session, supportsInputReplay, inputReplayMode == .idle, recordingState == .idle else {
            throw InputReplaySessionIssue.unavailable
        }
        return session
    }

    private func detachDrainedCore(closingCore: Bool = false) {
        assert(!playback.isPlayingContinuously && !hasContinuousFrameInFlight && !hasPendingFrame,
               "Drain accepted playback before detaching the core.")
        playback.detach()
        lifecycle.detachCore(closing: closingCore)
    }

    private func prepareInputReplay() {
        releaseInput()
        clearHistory()
        audio.clear()
        speed = 1
    }

    private func completeInputPlayback() {
        paused = true
        audio.clear()
        switch replaySession.finishPlayback(lastFrame: video.frame?.full) {
        case .matches: status = "回放完成，最后一帧一致。"
        case .differs: status = "回放完成，最后一帧与录制时不同。"
        case .unavailable: status = "回放完成。"
        }
    }

    private func flushMemory() throws {
        guard let session, !inputReplayMode.isPlayback else { return }
        receiveBatteryCheckpoint(waitingFor: session)
        try cartridgeSaves.flush(in: session, performance: performance)
    }

    private func receiveBatteryCheckpoint(waitingFor session: MacCoreSession? = nil) {
        if let error = cartridgeSaves.receive(waitingFor: session) { status = RuntimeAlerts.message(for: error) }
    }

    /// The retirement command has already drained accepted playback and checkpoint work.
    private func releaseDrainedSession(closingCore: Bool = false) -> (@Sendable () -> Void)? {
        playback.stopPolling()
        receiveBatteryCheckpoint()
        stopRecording()
        audio.stop()
        let writeReport = performanceReportWriter()
        performance = nil
        inputRouter.removeKeyboardMonitor()
        stopDSLiveMicrophone()
        threeDSCamera.reset()
        detachDrainedCore(closingCore: closingCore)
        snapshots.endGame()
        replaySession.endGame()
        linkedGame = nil
        linkedByInfrared = false
        linkedByGBAWireless = false
        linkedEReader = false
        lifecycle.clearSaveOwnership()
        dsLinkRole = nil
        dsLinkBatterySize = 0
        dsResolution = .native
        dsNetworkDNS = nil
        gameBoyModel = .automatic
        threeDSResolution = .native
        threeDSTexturePackActive = false
        supportsMBC3BatteryExchange = false
        game = nil
        supportsSnapshots = false
        cheats = []
        cheatFile = nil
        video.end()
        slots = []
        alternateThreeDSSlots = []
        microphone.clearClip()
        gameBoyPrinter.endSession()
        pocketWalkerAttached = false
        threeDSStereo = ThreeDSStereoSettings()
        inputRouter.resetSession()
        stopMicrophone(includingLive: false)
        clearHistory()
        paused = false
        framesPerSecond = 0
        return writeReport
    }

    private func performanceReportWriter() -> (@Sendable () -> Void)? {
        guard let performance, let session else { return nil }
        let source = "macos-\(game?.platform.rawValue ?? "core")"
        let targetFPS = session.metadata.framesPerSecond
        let counters = audio.performanceCounters
        return {
            do {
                try performance.writeReport(source: source, targetFPS: targetFPS, audio: counters)
            } catch {
                NSLog("Handheld Studio performance report: %@", error.localizedDescription)
            }
        }
    }

    private func attachPlayback(to session: MacCoreSession) {
        playback.attach(to: session, audio: audio, performance: performance)
    }

    private func tick() {
        guard let session else { return }
        playback.notePoll(performance: performance)
        guard !isSnapshotOperationInProgress, !isRetiringGame, coreTransitionID == nil else { return }
        let rewindControls = rewinding && !paused ? inputSnapshot() : nil
        if rewinding, rewindControls?.rewindHeld != true { playback.endHeldRewind() }
        receiveWorkerFrame()
        if !hasPendingFrame {
            let shouldUpdateCounters = playback.advanceOnPoll(
                paused: paused, supportsRewind: supportsRewind, liveCamera: threeDSLiveCameraActive,
                forward: { self.forwardOptions(rewindControls ?? self.inputSnapshot()) },
                prepareRewind: { self.prepareRewindAudio(in: session) },
                manual: { self.submitManualFrame($0, in: session) }
            )
            guard shouldUpdateCounters else { return }
        }
        guard !rewinding, !playback.hasPendingRewind else { return }
        if let rate = playback.measuredFrameRate(at: .now) { framesPerSecond = rate }
        receiveBatteryCheckpoint()
        if !inputReplayMode.isPlayback {
            cartridgeSaves.scheduleIfDue(in: session, performance: performance)
        }
    }

    private func submitManualFrame(_ work: MacPlaybackScheduler.ManualFrame, in session: MacCoreSession) {
        switch work {
        case .pausedStep:
            submitRequestedFrameStep(in: session)
        case .cameraPreview:
            if let camera = nextCameraUpload(in: session) {
                submitFrames(in: session, controls: inputSnapshot(), count: 0, camera: camera)
            }
        case .forward(let controls, let count):
            guard !paused else { return }
            let isReplay = inputReplayMode != .idle
            let replayInput = isReplay ? inputForNextFrame(or: InputReplay.Frame(controls.primary)) : nil
            guard !isReplay || replayInput != nil else { return }
            playback.noteManualFrameInterval(performance: performance)
            submitFrames(in: session, controls: controls, count: count,
                         camera: isReplay ? nil : nextCameraUpload(in: session), replayInput: replayInput)
        }
    }

    private func forwardOptions(_ controls: MacInputRouter.Snapshot) -> MacPlaybackScheduler.ForwardOptions {
        let needsWorker = coreTransitionID != nil || linkedGame != nil || dsLinkRole != nil || pocketWalkerAttached ||
            gameBoyPrinterConnected || capture.needsSoftwareFrames || threeDSLiveCameraActive || needsMicrophoneInput(controls)
        return .init(controls: controls, speed: speed, canChangeSpeed: canChangeSpeed, followsReplay: inputReplayMode != .idle,
                     needsWorker: needsWorker, supportsRewind: supportsRewind, muted: muted, rewindInterval: rewindInterval,
                     displayMode: displayMode)
    }

    private func needsMicrophoneInput(_ controls: MacInputRouter.Snapshot) -> Bool {
        supportsMicrophone && (microphone.needsManualFrames || controls.controllerMicrophoneHeld)
    }

    @discardableResult
    private func refreshContinuousInput(clearingAudio: Bool = false) -> Bool {
        guard playback.isPlayingContinuously, !paused, !inputRouter.keyboardRewindHeld else { return false }
        return playback.startContinuousIfEligible(forwardOptions(inputSnapshot()), clearingAudio: clearingAudio)
    }

    private func stopContinuousFrames() {
        if playback.stopContinuousPlayback() { receiveContinuousFrames() }
    }

    private func fencePlaybackFrames() {
        discardRequestedFrameStep()
        playback.cancelRewind()
        stopContinuousFrames()
        playback.waitForContinuousFrame()
        receiveContinuousFrames()
        drainAcceptedFrame()
    }

    private func suspendContinuousFrames(discardingVideo: Bool = false) {
        playback.suspendContinuousPlayback(discardingVideo: discardingVideo)
    }

    private func submitFrames(in session: MacCoreSession, controls: MacInputRouter.Snapshot, count: Int,
                              camera: MacPlaybackScheduler.CameraUpload?,
                              replayInput: InputReplay.Frame? = nil, stepping: Bool = false) {
        let needsMicrophone = count > 0 && replayInput == nil && needsMicrophoneInput(controls)
        var microphoneInput: DSMicrophoneController.FrameInput?
        if needsMicrophone {
            let held = controls.acceptsMicrophoneInput && (microphone.keyboardHeld || controls.controllerMicrophoneHeld)
            do { microphoneInput = try microphone.prepareFrameInput(held: held, frames: count) }
            catch {
                microphone.stopLive(in: session)
                status = error.localizedDescription
            }
        }
        let records = count == 1 && capture.state == .recording
        let recording = records ? MacFrameWorker.Recording(previousImage: capture.lastImage,
                                                          includesAudio: capture.format == .mp4) : nil
        let playbackMode = displayMode
        // An explicit step publishes an owned picture even when the display still holds every Metal frame lease.
        let mode = stepping && (playbackMode == .softwareMetal || playbackMode == .openGLMetal) ? .raster : playbackMode
        let cancellation = !records && count > 0 ? MacFrameWorker.Cancellation() : nil
        let presentation = MacPlaybackScheduler.Presentation(
            records: records, usesPeripherals: threeDSLiveCameraActive || needsMicrophone,
            stepping: stepping, camera: camera, replayInput: replayInput, cancellation: cancellation,
            presentationEpoch: presentationEpoch)
        playback.submit(MacFrameWorker.Playback(
            controls: controls, replayInput: replayInput, frames: count, startingFrame: playback.guestFrames,
            rewindInterval: rewindInterval,
            cameraPixels: camera?.frame.pixels, microphone: microphoneInput,
            collectPrinterOutput: gameBoyPrinterConnected,
            afterSequence: video.sequence(for: mode), displayMode: mode, recording: recording,
            speakerEpoch: count == 1 && !stepping && !muted ? captureSpeakerEpoch : nil, cancellation: cancellation),
            presentation: presentation)
    }

    private func drainAcceptedFrame() {
        playback.waitForAcceptedFrame()
        receiveWorkerFrame()
    }

    private func receiveWorkerFrame() {
        switch playback.takeWorkerDelivery() {
        case .rewind(let result):
            if !isRetiringGame, case .redrawn(let image?) = result { video.present(image) }
        case .playback(let frame, let presentation):
            receivePlaybackFrame(frame, pending: presentation)
        case nil: break
        }
    }

    private func receivePlaybackFrame(_ frame: MacFrameWorker.PlaybackDelivery, pending: MacPlaybackScheduler.Presentation) {
        defer {
            if pending.stepping { playback.finishStep() }
            if pending.records { capture.finishAfterAcceptedFrame() }
            capture.restoreMetalDeliveryIfIdle(in: session, video: video)
        }
        gameBoyPrinter.accept(frame.printStrips) { status = "无法显示打印图像。" }
        if let camera = pending.camera, threeDSCamera.activeCaptureID == camera.captureID {
            if frame.acceptedCameraFrame { threeDSCamera.didPresent(camera.frame, captureID: camera.captureID) }
            else {
                let error = StudioError("无法更新 3DS 相机画面。")
                threeDSCamera.reportFailure(error, clearGuest: {})
                status = error.localizedDescription
            }
        }
        if let id = frame.rejectedMicrophone, microphone.rejectFrameInput(from: id) {
            status = "无法向 DS 麦克风送入实时音频。"
        }
        if let checkpoint = frame.checkpoint { playback.appendCheckpoint(checkpoint) }
        if let failure = frame.failure {
            handleCoreFailure(failure)
            return
        }
        let committedReplayFrame = pending.replayInput != nil && frame.frames == 1
        if committedReplayFrame, let replayInput = pending.replayInput {
            replaySession.didRunFrame(replayInput)
        }
        let presentsCurrentFrame = (!paused || pending.stepping) && pending.presentationEpoch == presentationEpoch
        // A load drains an accepted step before publishing the restored picture.
        // An accepted input replay frame can supply the final digest before the core is detached.
        let allowsPresentation = (!isRetiringGame || committedReplayFrame) && (!isSnapshotOperationInProgress || pending.stepping)
        if allowsPresentation, committedReplayFrame || presentsCurrentFrame, let image = frame.image {
            if let produced = frame.producedAt { performance?.record(.frameDelivery, since: produced) }
            video.present(image)
        }
        if let epoch = frame.speakerEpoch, epoch == captureSpeakerEpoch,
           !muted, !paused, !isSnapshotOperationInProgress {
            frame.samples.withUnsafeBufferPointer { samples in
                guard let start = samples.baseAddress, !samples.isEmpty else { return }
                performance?.noteCoreAudio(frames: samples.count / 2)
                audio.enqueue(start, frames: samples.count / 2)
            }
        }
        if let image = frame.recordingImage { capture.append(frame: image) { frame.samples } }
        if committedReplayFrame, replaySession.playbackHasEnded { completeInputPlayback() }
    }

    private func receiveContinuousFrames() {
        guard let result = playback.takeContinuousDelivery() else { return }
        if !isSnapshotOperationInProgress, !paused, let image = result.image {
            if let produced = result.frameProducedAt { performance?.record(.frameDelivery, since: produced) }
            video.present(image)
        }
        if let checkpoint = result.checkpoint { playback.appendCheckpoint(checkpoint) }
        if let failure = result.failure { handleCoreFailure(failure) }
    }

    private func handleCoreFailure(_ message: String) {
        paused = true
        stopMicrophone()
        stopRecording()
        replaySession.interruptPlayback()
        status = message
    }

    private func inputSnapshot(overriding input: InputReplay.Frame? = nil) -> MacInputRouter.Snapshot {
        return inputRouter.snapshot(platform: game?.platform.romPlatform, secondPlayer: linkedGame != nil,
                                    dsLinkRole: dsLinkRole, overriding: input?.emulationInput)
    }

    private func inputForNextFrame(or live: InputReplay.Frame) -> InputReplay.Frame? {
        if replaySession.recordingLimitReached {
            let recordingSession = session
            Task { @MainActor [weak self] in
                guard let self, session === recordingSession, !isGameTransitionInProgress,
                      !isSnapshotOperationInProgress, replaySession.recordingLimitReached else { return }
                do { try await stopInputRecordingInBackground() }
                catch {
                    paused = true
                    status = RuntimeAlerts.message(for: error)
                }
            }
            return nil
        }
        if replaySession.playbackHasEnded {
            completeInputPlayback()
            return nil
        }
        return replaySession.nextInput(or: live)
    }

    private var displayMode: MacCoreSession.DisplayMode {
        video.displayMode(requiresRaster: capture.needsSoftwareFrames || inputReplayMode != .idle)
    }

    func openGLReadbackCount() async -> UInt64 {
        guard let session else { return 0 }
        return (try? await session.command { rb_opengl_readback_count($0) }) ?? 0
    }

    func disableSoftwareMetalPresentation() {
        video.disableSoftwareMetal(in: session)
    }

    func disableDirectMetalPresentation() {
        guard let session else { return }
        let sessionID = session.id
        video.disableDirectMetal(in: session, paused: paused) { [weak self] in
            self?.session?.id == sessionID
        }
    }

    private func prepareRewindAudio(in session: MacCoreSession) {
        suspendContinuousFrames()
        stopMicrophone()
        captureSpeakerEpoch &+= 1
        audio.clear()
        // A retired forward job may already be sending audio. Drain its samples before a restore.
        session.perform { [audio] _ in audio.clear() }
    }

    private func clearHistory() {
        playback.clearRewindHistory()
    }

    private func installInputMonitor() {
        inputRouter.installKeyboardMonitor { [weak self] in
            guard let self, self.game != nil else { return nil }
            let liveInput = self.inputReplayMode == .idle
            return .init(secondPlayer: self.linkedGame != nil, speedCommands: liveInput && self.canChangeSpeed,
                         microphone: liveInput && self.supportsMicrophone)
        } perform: { [weak self] action in
            guard let self else { return }
            if case .microphone(let pressed) = action {
                self.microphone.keyboardHeld = pressed && !self.paused && !self.rewinding
            }
            if self.rewinding, !self.inputSnapshot().rewindHeld { self.playback.endHeldRewind() }
            self.refreshContinuousInput()
        }
    }

}
