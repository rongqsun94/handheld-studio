import Foundation
import ModernPlatforms
import Testing
@testable import HandheldStudio

@Test @MainActor
func studioImportLaunchIntentPreservesSelectionAndOnlyAutoPlaysOneGame() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: "studio-import-intent-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appending(path: "First.gba")
    let second = root.appending(path: "Second.nds")
    for url in [first, second] { try Data([1]).write(to: url) }

    let paths = StudioPaths(data: root.appending(path: "Library", directoryHint: .isDirectory))
    let library = Library(paths: paths)
    let runtime = Runtime(paths: paths)
    let coordinator = StudioCoordinator(library: library, runtime: runtime, switchMotion: SwitchMotionSession(),
                                        engineOverride: { _ in nil })
    library.choose(.ds)
    library.search = "previous search"

    let imported = try await coordinator.importGames([first, first], intent: .library)
    guard case .builtIn(let cartridge, printer: false, installing: false)? = imported else {
        Issue.record("Repeated imports of one known game should produce one built-in launch.")
        return
    }
    #expect(library.games.map(\.id) == [cartridge.id])
    #expect(library.selected == cartridge.id)
    #expect(library.platform == .gba)
    #expect(library.search.isEmpty)
    #expect(coordinator.launchAfterImport([cartridge], intent: .library, hasActiveGame: true) == nil)

    let finder = coordinator.launchAfterImport([cartridge], intent: .openDocument, hasActiveGame: true)
    guard case .builtIn(let openedCartridge, printer: false, installing: false)? = finder else {
        Issue.record("Finder opening one cartridge should allow replacing the running game.")
        return
    }
    #expect(openedCartridge.id == cartridge.id)

    let batch = try await coordinator.importGames([first, second], intent: .openDocument)
    #expect(batch == nil)
    #expect(library.games.count == 2)
    #expect(library.selection?.url == second)
    #expect(library.platform == .ds)
    #expect(runtime.game == nil)

    var switchGame = Game(id: UUID(), url: root.appending(path: "Switch.nro"), platform: .switchConsole)
    switchGame.preferredSwitchEngine = ModernEngine.ryubing.rawValue
    let defaultSwitch = coordinator.launchAfterImport([switchGame], intent: .openDocument, hasActiveGame: false)
    guard case .external(let preferred)? = defaultSwitch else {
        Issue.record("Finder should use the Switch game's preferred external engine.")
        return
    }
    #expect(preferred.engine == .ryubing)
    #expect(preferred.motionMode == nil)

    let motionIntent = StudioCoordinator.ImportIntent.commandLine(motion: .pokeBallPlus)
    let forcedSwitch = coordinator.launchAfterImport([switchGame], intent: motionIntent, hasActiveGame: true)
    guard case .external(let forced)? = forcedSwitch else {
        Issue.record("Explicit Switch motion from the command line should use Eden.")
        return
    }
    #expect(forced.engine == .eden)
    #expect(forced.motionMode == .controller(.pokeBallPlus))
    let cartridgeWithMotion = coordinator.launchAfterImport([cartridge], intent: motionIntent, hasActiveGame: true)
    guard case .builtIn(let unaffected, printer: false, installing: false)? = cartridgeWithMotion else {
        Issue.record("Switch motion arguments should not change a GBA launch.")
        return
    }
    #expect(unaffected.id == cartridge.id)
}

@Test @MainActor
func studioExternalEngineSelectionKeepsTheExistingPreferenceKeys() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "studio-engine-selection-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let suite = "studio-engine-selection-\(UUID())"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    let paths = StudioPaths(data: root.appending(path: "Library", directoryHint: .isDirectory))
    let coordinator = StudioCoordinator(library: Library(paths: paths), runtime: Runtime(paths: paths),
                                        switchMotion: SwitchMotionSession(), preferences: preferences)
    let prior = root.appending(path: "Previous Eden.app", directoryHint: .isDirectory)
    preferences.set(prior.path, forKey: "edenPath")
    #expect(coordinator.engineOverride(.eden)?.path == prior.path)

    let application = root.appending(path: "Eden.app", directoryHint: .isDirectory)
    #expect(throws: StudioCoordinator.Issue.invalidExternalApplication(.eden)) {
        try coordinator.selectEngineApplication(application, for: .eden)
    }
    #expect(preferences.string(forKey: "edenPath") == prior.path)
    #expect(RuntimeAlerts.message(for: StudioCoordinator.Issue.invalidExternalApplication(.eden)).contains("Eden"))

    let executable = application.appending(path: "Contents/MacOS/eden")
    try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    try coordinator.selectEngineApplication(application, for: .eden)
    #expect(preferences.string(forKey: "edenPath") == application.path)
    #expect(coordinator.engineOverride(.eden)?.path == application.path)
    #expect(coordinator.engineOverride(.azahar) == nil)
}

private enum UnavailableStandaloneTarget: CaseIterable, Sendable {
    case missingApplication, missingGame, nonregularGame
}

@Test(.enabled(if: FileManager.default.fileExists(atPath: ".build/fixtures/varooom-3d.gba") &&
                   (try? StudioPaths().core("mgba_libretro.dylib")) != nil),
      arguments: UnavailableStandaloneTarget.allCases) @MainActor
fileprivate func studioStandalonePreflightPreservesActiveNativeSession(_ target: UnavailableStandaloneTarget) async throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "studio-standalone-preflight-\(UUID())", directoryHint: .isDirectory)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }
    let paths = StudioPaths(data: root.appending(path: "Library"))
    let library = Library(paths: paths)
    let rom = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures/varooom-3d.gba")
    let playing = try #require(try library.insert([rom]))
    let runtime = Runtime(paths: paths)
    runtime.muted = true
    defer { runtime.terminate() }
    try await runtime.openInBackground(playing)
    runtime.togglePause()
    let current = try #require(runtime.snapshotSessionIdentity)
    let picture = try #require(runtime.video.frame)
    let saveDirectory = paths.gameDirectory(playing)

    let externalROM = root.appending(path: "External.nro")
    switch target {
    case .missingApplication: try Data([1]).write(to: externalROM)
    case .missingGame: break
    case .nonregularGame: try files.createDirectory(at: externalROM, withIntermediateDirectories: false)
    }
    let external = Game(id: UUID(), url: externalROM, platform: .switchConsole)
    let missingApplication = root.appending(path: "Missing Eden.app", directoryHint: .isDirectory)
    let coordinator = StudioCoordinator(library: library, runtime: runtime, switchMotion: SwitchMotionSession(),
                                        engineOverride: { _ in nil })
    do {
        try await coordinator.launchExternal(.init(game: external, engine: .eden, applicationOverride: missingApplication)) { error in
            Issue.record("Unexpected engine process callback: \(error)")
        }
        Issue.record("An unavailable standalone target passed preflight.")
    } catch let issue as ModernLaunchError {
        switch (target, issue) {
        case (.missingApplication, .emulatorNotFound(.eden)): break
        case (.missingGame, .fileNotReadable(let file)), (.nonregularGame, .fileNotReadable(let file)):
            #expect(file == externalROM)
        default: Issue.record("Preflight reported the wrong launch issue: \(issue)")
        }
    }

    #expect(runtime.game?.id == playing.id)
    #expect(runtime.snapshotSessionIdentity == current)
    #expect(runtime.paused && !runtime.isGameTransitionInProgress)
    #expect(runtime.video.frame === picture)
    #expect((try? SaveProfileAccess(saveDirectory)) == nil)
}

@Test(.enabled(if: FileManager.default.fileExists(atPath: ".build/fixtures/conways-conquerors.gbc") &&
                   FileManager.default.fileExists(atPath: ".build/fixtures/varooom-3d.gba") &&
                   (try? StudioPaths().core("mgba_libretro.dylib")) != nil)) @MainActor
func studioCableAdoptionLeavesProgressIntactWhenAGameOpensDuringItsProbe() async throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "studio-cable-adoption-\(UUID())", directoryHint: .isDirectory)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }
    let fixtures = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures")
    let rom = fixtures.appending(path: "conways-conquerors.gbc")
    let firstROM = root.appending(path: "First.gbc")
    let secondROM = root.appending(path: "Second.gbc")
    for url in [firstROM, secondROM] { try files.copyItem(at: rom, to: url) }

    let paths = StudioPaths(data: root.appending(path: "Library"))
    let library = Library(paths: paths)
    let first = try #require(try library.insert([firstROM]))
    let second = try #require(try library.insert([secondROM]))
    let local = try #require(try library.insert([fixtures.appending(path: "varooom-3d.gba")]))
    let original = Data(repeating: 0x12, count: 8 * 1024)
    let linked = Data(repeating: 0x3b, count: original.count)
    let originalSave = paths.classicBatteryURL(first)
    try files.createDirectory(at: originalSave.deletingLastPathComponent(), withIntermediateDirectories: true)
    try original.write(to: originalSave)
    let workspace = paths.linkDirectory(.gameBoy, first, with: second)
    try files.createDirectory(at: workspace, withIntermediateDirectories: true)
    let savedLink = workspace.appending(path: "Player 1.sav")
    try linked.write(to: savedLink)

    let runtime = Runtime(paths: paths)
    runtime.muted = true
    defer { runtime.terminate() }
    let coordinator = StudioCoordinator(library: library, runtime: runtime, switchMotion: SwitchMotionSession(),
                                        engineOverride: { _ in nil })
    let gate = MacCoreWorkerGate()
    defer { gate.release() }
    try await gate.waitUntilHeld()
    let probe = MainRunLoopProbe()
    defer { probe.stop() }
    var probing = false
    let adoption = Task { @MainActor in
        probing = true
        try await coordinator.adoptCableSaves(first: first, second: second, sides: [.player1])
    }
    try await waitForMacCoreTestCondition("Checking the cable save capacity blocked the main actor") {
        probing && gate.isHoldingWorker && probe.ticks >= 4
    }
    let opening = Task { @MainActor in try await runtime.openInBackground(local) }
    try await waitForMacCoreTestCondition("The local game could not start opening during the probe") {
        runtime.isOpeningGame && gate.isHoldingWorker
    }
    gate.release()
    try await opening.value
    await #expect(throws: StudioError.self) { try await adoption.value }
    #expect(runtime.game?.id == local.id)
    #expect(library.games.first { $0.id == first.id }?.classicSaveProfile == nil)
    #expect(try Data(contentsOf: originalSave) == original)
    #expect(try Data(contentsOf: savedLink) == linked)

    try await runtime.closeInBackground()
    try await coordinator.adoptCableSaves(first: first, second: second, sides: [.player1])
    let adopted = try #require(library.games.first { $0.id == first.id })
    #expect(adopted.classicSaveProfile != nil)
    #expect(try Data(contentsOf: paths.classicBatteryURL(adopted)) == linked)
    #expect(try Data(contentsOf: originalSave) == original)
    #expect(try Data(contentsOf: savedLink) == linked)
    #expect(library.games.first { $0.id == second.id }?.classicSaveProfile == nil)
}
