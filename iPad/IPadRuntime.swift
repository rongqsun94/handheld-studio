import AVFoundation
import Combine
import Foundation
import GameController
import ROMCatalog
import StudioCoreSupport
import UIKit

enum IPadRuntimeIssue: Error {
    case missingCore(String)
}

@MainActor
final class IPadVideoFeed: ObservableObject {
    struct Presentation {
        enum Content {
            case metal(SoftwareEmulationWorker.Frame)
            case cpu(CPUFrame)
        }

        fileprivate let id: UInt64
        fileprivate let stateRevision: UInt64
        let content: Content
    }

    @Published fileprivate(set) var frame: Presentation?
    fileprivate(set) var stateRevision: UInt64 = 0
    fileprivate(set) var performance: EmulationPerformance?
}

@MainActor
final class IPadRuntime: ObservableObject {
    private struct CPUFrameRequest {
        let id: UInt64
        let frame: SoftwareEmulationWorker.Frame
        let replacesVisibleFrame: Bool
    }

    @Published private(set) var game: IPadGame?
    @Published private(set) var isPaused = false
    @Published private(set) var isTransitioning = false
    @Published private(set) var hasSaveState = false
    @Published private(set) var supportsCheats = false
    @Published private(set) var hasHardwareKeyboard = false
    @Published private(set) var cheats: [EmulationCheat] = []
    @Published private(set) var saveError: String?
    @Published private(set) var closeError: String?
    @Published var volume = 1.0 {
        didSet {
            audio.volume = Float(volume)
            UserDefaults.standard.set(volume, forKey: "PlayerVolume")
        }
    }

    let video = IPadVideoFeed()
    private let audio: AudioOutput
    private let worker: SoftwareEmulationWorker
    private var frameTask: Task<Void, Never>?
    private var issueTask: Task<Void, Never>?
    private var cpuFrameTask: Task<Void, Never>?
    private var pendingCPUFrame: CPUFrameRequest?
    private var presentationID: UInt64 = 0
    private var admittedPreviewRevision: UInt64?
    private var usesMetal = false
    private var sessionID: UUID?
    private var playbackGeneration: UUID?
    private var pauseRequestedDuringTransition = false
    private var inputTimer: Timer?
    private var touchInput = EmulationInput()
    private var sampleRate: Double = 0
    private var performance: EmulationPerformance? { video.performance }
    private var lastInputPoll: UInt64?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var backgroundCheckpointID: UUID?
    private static let keyboardBindings: [GCKeyCode: RetroButton] = [
        .upArrow: .up, .downArrow: .down, .leftArrow: .left, .rightArrow: .right,
        .keyX: .a, .keyZ: .b, .keyA: .x, .keyS: .y,
        .keyQ: .l, .keyW: .r, .returnOrEnter: .start, .keypadEnter: .start, .rightShift: .select,
    ]
    private static let shortcutModifiers: [GCKeyCode] = [
        .leftGUI, .rightGUI, .leftControl, .rightControl, .leftAlt, .rightAlt,
    ]

    init() {
        let audio = AudioOutput()
        self.audio = audio
        let worker = SoftwareEmulationWorker(audio: audio)
        self.worker = worker
        if let stored = UserDefaults.standard.object(forKey: "PlayerVolume") as? Double {
            volume = min(1, max(0, stored))
        }
        audio.volume = Float(volume)

        let frames = worker.frames
        frameTask = Task { [weak self] in
            for await frame in frames {
                guard let self else { return }
                receiveFrame(frame)
            }
        }
        let issues = worker.issues
        issueTask = Task { [weak self] in
            for await issue in issues {
                guard let self else { return }
                if issue.sessionID == sessionID { showIssue(issue.detail) }
            }
        }
    }

    deinit {
        inputTimer?.invalidate()
        frameTask?.cancel()
        issueTask?.cancel()
        cpuFrameTask?.cancel()
    }

    func start(_ game: IPadGame, in library: IPadLibrary) async throws {
        guard sessionID == nil, !isTransitioning else { return }
        let coreName = game.platform == .nds ? "MelonDS" : "MGBA"
        guard let frameworks = Bundle.main.privateFrameworksURL else { throw IPadRuntimeIssue.missingCore(coreName) }
        let framework = frameworks.appending(path: "\(coreName).framework", directoryHint: .isDirectory)
        guard let bundle = Bundle(url: framework), let core = bundle.executableURL,
              let coreID = bundle.object(forInfoDictionaryKey: "HandheldCoreBuildID") as? String else {
            throw IPadRuntimeIssue.missingCore(coreName)
        }
        #if targetEnvironment(simulator)
        let target: SoftwareEmulationWorker.Configuration.IPadCoreTarget = .simulator
        #else
        let target: SoftwareEmulationWorker.Configuration.IPadCoreTarget = .device
        #endif
        let id = UUID()
        let configuration = SoftwareEmulationWorker.Configuration(
            id: id, platform: game.platform, core: core, rom: library.romURL(for: game),
            saveFolder: library.saveFolder(for: game), dsImagesFolder: library.dsSystemFolder,
            contentID: game.id, coreBuildID: coreID, iPadCoreTarget: target
        )
        isTransitioning = true
        pauseRequestedDuringTransition = false
        defer { isTransitioning = false }
        let loaded = try await worker.open(configuration)
        sessionID = id
        self.game = game
        isPaused = pauseRequestedDuringTransition
        saveError = nil
        dismissCloseError()
        sampleRate = loaded.sampleRate
        hasSaveState = loaded.hasSaveState
        supportsCheats = loaded.supportsCheats
        cheats = loaded.cheats
        usesMetal = ProcessInfo.processInfo.environment["HANDHELD_METAL_DISPLAY"] != "0" && SoftwareMetalDisplay.isAvailable
        video.performance = loaded.performance
        refreshKeyboardConnection()
        if !isPaused { run(id) }
    }

    func pause() {
        if isTransitioning { pauseRequestedDuringTransition = true }
        guard let id = sessionID, !isPaused else { return }
        isPaused = true
        playbackGeneration = nil
        worker.pause(id)
        stopInputAndAudio()
    }

    func resume() {
        guard let id = sessionID, isPaused, !isTransitioning else { return }
        run(id)
    }

    func stop() async {
        guard let id = sessionID, !isTransitioning else { return }
        let wasPlaying = !isPaused && playbackGeneration != nil
        isTransitioning = true
        pauseRequestedDuringTransition = false
        isPaused = true
        playbackGeneration = nil
        stopInputAndAudio()
        if let failure = await worker.closeWithBatteryFailure(id) {
            closeError = IPadRuntimeMessages.closeFailure(failure)
            isTransitioning = false
            if wasPlaying, !pauseRequestedDuringTransition {
                run(id, unlessFaulted: true)
            }
            return
        }
        sessionID = nil
        game = nil
        isPaused = false
        hasSaveState = false
        supportsCheats = false
        cheats = []
        pendingCPUFrame = nil
        admittedPreviewRevision = nil
        video.performance = nil
        video.stateRevision = 0
        video.frame = nil
        isTransitioning = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func dismissCloseError() {
        if closeError != nil { closeError = nil }
    }

    func checkpointInBackground() {
        guard let id = sessionID, backgroundCheckpointID == nil else { return }
        let checkpointID = UUID()
        backgroundCheckpointID = checkpointID
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Save cartridge progress") { [weak self] in
            self?.endBackgroundCheckpoint(checkpointID)
        }
        Task { [weak self, worker] in
            await worker.checkpoint(id)
            self?.endBackgroundCheckpoint(checkpointID)
        }
    }

    private func endBackgroundCheckpoint(_ checkpointID: UUID) {
        guard backgroundCheckpointID == checkpointID else { return }
        if backgroundTask != .invalid { UIApplication.shared.endBackgroundTask(backgroundTask) }
        backgroundTask = .invalid
        backgroundCheckpointID = nil
    }

    func setButton(_ button: RetroButton, pressed: Bool) {
        let mask = button.mask
        if pressed && !isPaused && !isTransitioning {
            touchInput.buttons |= mask
        } else {
            touchInput.buttons &= ~mask
        }
        submitInput()
    }

    func setTouch(x: Double, y: Double) {
        guard game?.platform == .nds, !isPaused, !isTransitioning,
              let touch = ControllerInputMapper.stackedTouch(x: x, y: y) else { return }
        touchInput.touchX = touch.x
        touchInput.touchY = touch.y
        touchInput.touchDown = true
        submitInput()
    }

    func endTouch() {
        touchInput.touchDown = false
        submitInput()
    }

    func refreshKeyboardConnection() {
        updateKeyboardConnection(GCKeyboard.coalesced != nil)
    }

    func saveState() async throws {
        let id = try currentID()
        try await worker.saveState(id)
        if sessionID == id { hasSaveState = true }
    }

    func loadState() async throws {
        let id = try currentID()
        let restored = try await worker.loadState(id)
        guard sessionID == id, !isTransitioning, restored.stateRevision >= video.stateRevision else { return }
        if let preview = restored.preview {
            receiveFrame(preview)
        } else if restored.stateRevision > video.stateRevision {
            video.stateRevision = restored.stateRevision
            pendingCPUFrame = nil
            video.frame = nil
        }
    }

    func useCPUFallback(for id: UUID) {
        guard sessionID == id, usesMetal, let visible = video.frame, case .metal(let frame) = visible.content else { return }
        usesMetal = false
        endTouch()
        queueCPUFrame(.init(id: visible.id, frame: frame, replacesVisibleFrame: true))
    }

    private func acceptsFrame(_ frame: SoftwareEmulationWorker.Frame) -> Bool {
        frame.sessionID == sessionID && !isTransitioning && frame.stateRevision >= video.stateRevision &&
            (frame.playbackGeneration == nil || frame.playbackGeneration == playbackGeneration)
    }

    private func receiveFrame(_ frame: SoftwareEmulationWorker.Frame) {
        guard acceptsFrame(frame) else { return }
        let isNewState = frame.stateRevision > video.stateRevision
        if frame.playbackGeneration == nil {
            // Keep the loaded picture available until a frame of this revision has reached the view.
            guard video.frame?.stateRevision != frame.stateRevision,
                  admittedPreviewRevision != frame.stateRevision else { return }
            admittedPreviewRevision = frame.stateRevision
        }
        video.stateRevision = frame.stateRevision
        presentationID &+= 1
        if usesMetal, frame.raster != nil {
            pendingCPUFrame = nil
            publish(.metal(frame), id: presentationID, from: frame)
        } else {
            if isNewState { video.frame = nil }
            queueCPUFrame(.init(id: presentationID, frame: frame, replacesVisibleFrame: false))
        }
    }

    private func queueCPUFrame(_ request: CPUFrameRequest) {
        if let pendingCPUFrame, request.frame.playbackGeneration != nil {
            // Keep the visible lease or loaded preview available if playback pauses during conversion.
            if pendingCPUFrame.replacesVisibleFrame, pendingCPUFrame.id == video.frame?.id { return }
            if pendingCPUFrame.frame.playbackGeneration == nil,
               pendingCPUFrame.frame.sessionID == request.frame.sessionID,
               pendingCPUFrame.frame.stateRevision == request.frame.stateRevision { return }
        }
        pendingCPUFrame = request
        prepareNextCPUFrame()
    }

    private func prepareNextCPUFrame() {
        guard cpuFrameTask == nil, let request = pendingCPUFrame else { return }
        pendingCPUFrame = nil
        let performance = self.performance
        let frame = request.frame
        cpuFrameTask = Task { [weak self] in
            let picture = await Task.detached(priority: .userInitiated) {
                Self.prepareCPUFrame(frame, performance: performance)
            }.value
            guard let self, !Task.isCancelled else { return }
            cpuFrameTask = nil
            if let picture { acceptPreparedCPUFrame(picture, for: request) }
            prepareNextCPUFrame()
        }
    }

    private nonisolated static func prepareCPUFrame(_ frame: SoftwareEmulationWorker.Frame,
                                                   performance: EmulationPerformance?) -> CPUFrame? {
        let layout: CPUFrame.Layout = frame.dsScreenBounds == nil ? .single : .stackedDS
        guard let raster = frame.raster else { return frame.image.map { CPUFrame($0, layout: layout) } }
        let start = performance.map { _ in DispatchTime.now().uptimeNanoseconds }
        guard let copy = raster.copyForCPU() else { return nil }
        let picture = CPUFrame(copy.image, layout: layout)
        if let start {
            performance?.record(.presentationCopy, since: start)
            performance?.notePresentationCopy(bytes: copy.pixels.count)
        }
        return picture
    }

    private func acceptPreparedCPUFrame(_ picture: CPUFrame, for request: CPUFrameRequest) {
        let frame = request.frame
        guard frame.sessionID == sessionID, frame.stateRevision == video.stateRevision else { return }
        if request.replacesVisibleFrame {
            guard video.frame?.id == request.id else { return }
        } else if frame.playbackGeneration == nil {
            guard video.frame?.stateRevision != frame.stateRevision else { return }
        } else {
            guard acceptsFrame(frame), request.id > (video.frame?.id ?? 0) else { return }
        }
        publish(.cpu(picture), id: request.id, from: frame)
    }

    private func publish(_ content: IPadVideoFeed.Presentation.Content, id: UInt64, from frame: SoftwareEmulationWorker.Frame) {
        if let publishedAt = frame.publishedAt { performance?.record(.frameDelivery, since: publishedAt) }
        video.frame = .init(id: id, stateRevision: frame.stateRevision, content: content)
    }

    func addCheat(title: String, code: String) async throws {
        let id = try currentID()
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = try await worker.addCheat(id, title: label.isEmpty ? IPadRuntimeMessages.unnamedCheat : label, code: code)
        if sessionID == id { cheats = updated }
    }

    func setCheat(id: UUID, enabled: Bool) async throws {
        let session = try currentID()
        let updated = try await worker.setCheat(session, cheat: id, enabled: enabled)
        if sessionID == session { cheats = updated }
    }

    func removeCheat(id: UUID) async throws {
        let session = try currentID()
        let updated = try await worker.removeCheat(session, cheat: id)
        if sessionID == session { cheats = updated }
    }

    private func currentID() throws -> UUID {
        guard let sessionID, !isTransitioning else { throw SoftwareEmulationError.inactive }
        return sessionID
    }

    private func showIssue(_ detail: SoftwareEmulationWorker.Issue.Detail) {
        switch detail {
        case .core(let error):
            if isTransitioning { pauseRequestedDuringTransition = true }
            isPaused = true
            playbackGeneration = nil
            stopInputAndAudio()
            saveError = IPadRuntimeMessages.message(for: error)
        case .battery(let failure):
            saveError = IPadRuntimeMessages.message(for: failure)
        }
    }

    private func run(_ id: UUID, unlessFaulted: Bool = false) {
        guard let generation = worker.resume(id, unlessFaulted: unlessFaulted) else {
            isPaused = true
            return
        }
        playbackGeneration = generation
        isPaused = false
        startAudio()
        // Poll GameController on the UI side. The worker receives value snapshots and never waits on the UI.
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollInput() }
        }
        timer.tolerance = 0.001
        RunLoop.main.add(timer, forMode: .common)
        inputTimer = timer
        submitInput()
    }

    private func stopInputAndAudio() {
        inputTimer?.invalidate()
        inputTimer = nil
        lastInputPoll = nil
        touchInput = EmulationInput()
        worker.setInput(touchInput)
        audio.stop()
    }

    private func pollInput() {
        if let performance {
            let now = DispatchTime.now().uptimeNanoseconds
            if let lastInputPoll { performance.record(.mainRunLoopInterval, nanoseconds: now - lastInputPoll) }
            lastInputPoll = now
        }
        submitInput()
    }

    private func submitInput() {
        guard sessionID != nil, !isPaused else { return }
        let controller = GCController.controllers().lazy.compactMap(\.extendedGamepad).first
        let keyboard = GCKeyboard.coalesced
        updateKeyboardConnection(keyboard != nil)
        var input = touchInput
        input.buttons |= ControllerInputMapper.buttons(from: controller) | keyboardButtons(from: keyboard?.keyboardInput)
        worker.setInput(input)
    }

    private func updateKeyboardConnection(_ connected: Bool) {
        if hasHardwareKeyboard != connected { hasHardwareKeyboard = connected }
    }

    private func keyboardButtons(from input: GCKeyboardInput?) -> UInt16 {
        guard let input, input.isAnyKeyPressed,
              !Self.shortcutModifiers.contains(where: { input.button(forKeyCode: $0)?.isPressed == true })
        else { return 0 }
        let pressedKeys = Self.keyboardBindings.keys.lazy.filter { input.button(forKeyCode: $0)?.isPressed == true }
        return ControllerInputMapper.buttons(for: pressedKeys, mapping: Self.keyboardBindings)
    }

    private func startAudio() {
        guard sampleRate > 0 else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: .mixWithOthers)
            try session.setActive(true)
            try audio.start(sampleRate: sampleRate)
            audio.volume = Float(volume)
        } catch {
            saveError = IPadRuntimeMessages.audioUnavailable(error)
        }
    }
}
