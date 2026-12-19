import Foundation
import Testing
@testable import HandheldStudio

@Test(.enabled(if: FileManager.default.fileExists(atPath: ".build/fixtures/varooom-3d.gba") &&
                   (try? StudioPaths().core("mgba_libretro.dylib")) != nil)) @MainActor
func studioCoordinatorAdoptsDownloadPlayAfterAsyncClose() async throws {
    let fixture = try DownloadPlayFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let hostResult = Data(repeating: 0x31, count: fixture.originalHost.count)
    let sourceResult = Data(repeating: 0x52, count: fixture.originalSource.count)
    do {
        let workspace = try fixture.work.prepare()
        defer { withExtendedLifetime(workspace) {} }
        try fixture.writeRole(1, hostResult)
        try fixture.writeRole(2, sourceResult)
    }

    let rom = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: ".build/fixtures/varooom-3d.gba")
    let game = try #require(try fixture.library.insert([rom]))
    let runtime = Runtime(paths: fixture.paths)
    runtime.muted = true
    defer { runtime.terminate() }
    try await runtime.openInBackground(game)
    let coordinator = StudioCoordinator(library: fixture.library, runtime: runtime, switchMotion: SwitchMotionSession(),
                                        engineOverride: { _ in nil })
    let session = DSInfraredSession()

    let gate = MacCoreWorkerGate()
    defer { gate.release() }
    try await gate.waitUntilHeld()
    let probe = MainRunLoopProbe()
    defer { probe.stop() }
    let adoption = Task { @MainActor in
        try await coordinator.adoptDSDownloadPlaySaves(host: fixture.host, source: fixture.source, session: session)
    }
    try await waitForMacCoreTestCondition("Adopting DS Download Play saves blocked the main actor during close") {
        runtime.isRetiringGame && gate.isHoldingWorker && probe.ticks >= 4
    }
    #expect(runtime.game?.id == game.id)
    #expect(fixture.library.dsDownloadPlaySelection(host: fixture.host, source: fixture.source) == nil)
    gate.release()
    try await adoption.value
    #expect(runtime.game == nil)

    let reopened = Library(paths: fixture.paths)
    let host = try #require(reopened.games.first { $0.id == fixture.host.id })
    let source = try #require(reopened.games.first { $0.id == fixture.source.id })
    #expect(reopened.dsDownloadPlaySelection(host: host, source: source) == .migrated)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(host)) == hostResult)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(source)) == sourceResult)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(fixture.host)) == fixture.originalHost)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(fixture.source)) == fixture.originalSource)
}

@Test(arguments: [false, true]) @MainActor
func downloadPlayKeepsSaveLocksAndResolvesArchiveCommitOffMain(commit: Bool) async throws {
    let fixture = try DownloadPlayFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    _ = try fixture.work.prepare()
    let result = Data(repeating: 0x35, count: fixture.originalHost.count)
    try fixture.writeRole(1, result)
    let originalArchive = try Data(contentsOf: fixture.paths.library)
    let gate = DownloadPlayArchiveGate()
    let persistence = LibraryPersistence(paths: fixture.paths) { bytes, url in
        gate.hold()
        guard commit else { throw CocoaError(.fileWriteUnknown) }
        try bytes.write(to: url, options: .atomic)
    }
    let library = Library(persistence: persistence)
    let probe = MainRunLoopProbe()
    defer { probe.stop() }
    let adoption = Task { @MainActor in
        try await library.updateDownloadPlayInBackground(.adopt(host: fixture.host, source: fixture.source))
    }
    defer { gate.release() }
    try await waitForMacCoreTestCondition("Download Play archive write blocked the main run loop") {
        gate.isHolding && probe.ticks >= 4
    }
    #expect(library.dsDownloadPlaySelection(host: fixture.host, source: fixture.source) == nil)
    #expect(try Data(contentsOf: fixture.paths.library) == originalArchive)
    #expect(throws: StudioError.self) { try fixture.work.lockWorkspace() }
    #expect(throws: StudioError.self) { try SaveProfileAccess(fixture.work.role(1)) }
    #expect(throws: StudioError.self) { try SaveProfileAccess(fixture.paths.gameDirectory(fixture.host)) }
    #expect(throws: StudioError.self) { try SaveProfileAccess(fixture.paths.gameDirectory(fixture.source)) }
    #expect(throws: StudioError.self) { try library.markPlayed(fixture.host) }

    if commit { adoption.cancel() }
    gate.release()
    if commit {
        try await adoption.value
        #expect(library.dsDownloadPlaySelection(host: fixture.host, source: fixture.source) == .migrated)
        let host = try #require(library.games.first { $0.id == fixture.host.id })
        #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(host)) == result)
    } else {
        await #expect(throws: CocoaError.self) { try await adoption.value }
        #expect(try Data(contentsOf: fixture.paths.library) == originalArchive)
        #expect(library.dsDownloadPlaySelection(host: fixture.host, source: fixture.source) == nil)
        for game in [fixture.host, fixture.source] {
            var profile = game
            profile.dsSaveProfile = UUID()
            let parent = fixture.paths.dsBatteryDirectory(profile).deletingLastPathComponent()
            #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
        }
    }
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(fixture.host)) == fixture.originalHost)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(fixture.source)) == fixture.originalSource)
    #expect(try fixture.readRole(1) == result)
    _ = try fixture.work.lockWorkspace()
}

@Test(arguments: [false, true]) @MainActor
func delayedDownloadPlayPublicationPreservesNewerLibraryEdit(reloadStaleSettings: Bool) async throws {
    let fixture = try DownloadPlayFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    _ = try fixture.work.prepare()
    try fixture.writeRole(1, Data(repeating: 0x44, count: fixture.originalHost.count))
    let persistence = LibraryPersistence(paths: fixture.paths)
    let library = Library(persistence: persistence)
    let games = library.games
    let action = DSDownloadPlayLibrary.Action.adopt(host: fixture.host, source: fixture.source)
    let result = try await Task.detached { try persistence.performDownloadPlay(action, games: games) }.value
    let adopted = try #require(result)

    if reloadStaleSettings {
        try Library(paths: fixture.paths).markPlayed(fixture.host)
        #expect(throws: StudioError.self) { try library.setDSInterpreter(true, for: fixture.host) }
    } else {
        try library.markPlayed(fixture.host)
    }
    let latest = library.games
    #expect(latest.first { $0.id == fixture.host.id }?.lastPlayed != nil)
    #expect(library.dsDownloadPlaySelection(host: fixture.host, source: fixture.source) == .migrated)
    library.acceptArchiveSnapshot(adopted)
    #expect(library.games == latest)
    #expect(Library(paths: fixture.paths).games == latest)
}

@Test @MainActor
func adoptsDownloadPlayPairWithoutReplacingEitherOriginalSave() throws {
    let fixture = try DownloadPlayFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    var lock: SaveProfileAccess? = try fixture.work.prepare()
    #expect(try fixture.readRole(1) == fixture.originalHost)
    #expect(try fixture.readRole(2) == fixture.originalSource)
    let updatedHost = Data(repeating: 3, count: fixture.originalHost.count)
    try fixture.writeRole(1, updatedHost)
    _ = withExtendedLifetime(lock) {
        #expect(throws: StudioError.self) { try fixture.adopt() }
    }
    lock = nil

    // The original game can legitimately retain its save, for example after Memory Link.
    let staleLibrary = Library(paths: fixture.paths)
    try fixture.adopt()
    let selectedHost = try #require(fixture.library.games.first { $0.id == fixture.host.id })
    let selectedSource = try #require(fixture.library.games.first { $0.id == fixture.source.id })
    let batch = try #require(selectedHost.dsSaveProfile)
    #expect(selectedSource.dsSaveProfile == batch)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(selectedHost)) == updatedHost)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(selectedSource)) == fixture.originalSource)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(fixture.host)) == fixture.originalHost)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(fixture.source)) == fixture.originalSource)
    #expect(throws: StudioError.self) { try fixture.adopt() }
    #expect(throws: StudioError.self) {
        try staleLibrary.adoptDSDownloadPlaySaves(host: fixture.host, source: fixture.source)
    }

    let nextWork = DSDownloadPlaySaves(paths: fixture.paths, host: selectedHost, source: selectedSource)
    lock = try nextWork.prepare()
    let updatedSource = Data(repeating: 4, count: fixture.originalSource.count)
    try withExtendedLifetime(lock) {
        #expect(try fixture.readRole(1) == updatedHost)
        #expect(try fixture.readRole(2) == fixture.originalSource)
        try fixture.writeRole(2, updatedSource)
    }
    lock = nil
    try fixture.adopt()
    let newHost = try #require(fixture.library.games.first { $0.id == fixture.host.id })
    let newSource = try #require(fixture.library.games.first { $0.id == fixture.source.id })
    #expect(newHost.dsSaveProfile != batch)
    #expect(newHost.dsSaveProfile == newSource.dsSaveProfile)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(newSource)) == updatedSource)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(selectedSource)) == fixture.originalSource)
}

@Test @MainActor
func preservesDownloadPlayResultsWhenSinglePlayerProgressChanges() throws {
    let fixture = try DownloadPlayFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    _ = try fixture.work.prepare()
    let previousResult = Data(repeating: 7, count: fixture.originalHost.count)
    let updatedSingle = Data(repeating: 8, count: fixture.originalSource.count)
    try fixture.writeRole(1, previousResult)
    try updatedSingle.write(to: fixture.paths.dsBatteryURL(fixture.source), options: .atomic)
    #expect(throws: StudioError.self) { try fixture.adopt() }
    #expect(throws: StudioError.self) { _ = try fixture.work.prepare() }
    #expect(try fixture.readRole(1) == previousResult)
    #expect(try fixture.readRole(2) == fixture.originalSource)

    _ = try fixture.work.prepare(startFresh: true)
    #expect(try fixture.readRole(1) == fixture.originalHost)
    #expect(try fixture.readRole(2) == updatedSingle)
    let archive = fixture.work.directory.deletingLastPathComponent()
        .appending(path: "Archive/\(fixture.source.id.uuidString)", directoryHint: .isDirectory)
    let archived = try #require(FileManager.default.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil).first)
    #expect(try Data(contentsOf: archived.appending(path: "Player 1/Game.sav")) == previousResult)
    #expect(try Data(contentsOf: archived.appending(path: "Player 2/Game.sav")) == fixture.originalSource)
    #expect(FileManager.default.fileExists(atPath: archived.appending(path: "Baseline.json").path))
}

@Test @MainActor
func rejectsUnchangedAndWrongSizedDownloadPlayResults() throws {
    let fixture = try DownloadPlayFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    _ = try fixture.work.prepare()
    #expect(throws: StudioError.self) { try fixture.adopt() }
    try fixture.writeRole(2, Data(repeating: 9, count: 8192))
    #expect(throws: StudioError.self) { try fixture.adopt() }
    #expect(fixture.library.games.allSatisfy { $0.dsSaveProfile == nil })
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(fixture.source)) == fixture.originalSource)
}

@Test @MainActor
func switchesTheLatestDirectionalPairBetweenOriginalAndMigratedSaves() throws {
    let fixture = try DownloadPlayFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    #expect(fixture.library.dsDownloadPlaySelection(host: fixture.host, source: fixture.source) == nil)
    _ = try fixture.work.prepare()
    let migratedHost = Data(repeating: 3, count: fixture.originalHost.count)
    let migratedSource = Data(repeating: 4, count: fixture.originalSource.count)
    try fixture.writeRole(1, migratedHost)
    try fixture.writeRole(2, migratedSource)
    try fixture.adopt()

    let reopened = Library(paths: fixture.paths)
    let host = try #require(reopened.games.first { $0.id == fixture.host.id })
    let source = try #require(reopened.games.first { $0.id == fixture.source.id })
    #expect(reopened.dsDownloadPlaySelection(host: host, source: source) == .migrated)
    #expect(reopened.dsDownloadPlaySelection(host: source, source: host) == nil)
    do {
        let active = try SaveProfileAccess(fixture.paths.gameDirectory(source))
        _ = withExtendedLifetime(active) {
            #expect(throws: StudioError.self) { try reopened.setDSDownloadPlaySelection(.previous, host: host, source: source) }
        }
    }
    let originalSource = fixture.paths.dsBatteryURL(fixture.source)
    try FileManager.default.removeItem(at: originalSource)
    #expect(throws: StudioError.self) { try reopened.setDSDownloadPlaySelection(.previous, host: host, source: source) }
    #expect(reopened.dsDownloadPlaySelection(host: host, source: source) == .migrated)
    try fixture.originalSource.write(to: originalSource)
    try reopened.setDSDownloadPlaySelection(.previous, host: host, source: source)
    #expect(reopened.games.allSatisfy { $0.dsSaveProfile == nil })
    #expect(reopened.dsDownloadPlaySelection(host: host, source: source) == .previous)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(host)) == migratedHost)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(source)) == migratedSource)
    try FileManager.default.removeItem(at: fixture.paths.dsBatteryURL(source))
    #expect(throws: StudioError.self) { try reopened.setDSDownloadPlaySelection(.migrated, host: host, source: source) }
    #expect(reopened.games.allSatisfy { $0.dsSaveProfile == nil })
}

@Test @MainActor
func restoresAndReselectsPairedProgressAcrossRepeatedAdoptions() throws {
    let fixture = try DownloadPlayFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    _ = try fixture.work.prepare()
    let firstHostSave = Data(repeating: 3, count: fixture.originalHost.count)
    try fixture.writeRole(1, firstHostSave)
    try fixture.adopt()

    let firstHost = try #require(fixture.library.games.first { $0.id == fixture.host.id })
    let firstSource = try #require(fixture.library.games.first { $0.id == fixture.source.id })
    let firstProfile = try #require(firstHost.dsSaveProfile)
    let reopened = Library(paths: fixture.paths)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(firstHost)) == firstHostSave)

    let next = DSDownloadPlaySaves(paths: fixture.paths, host: firstHost, source: firstSource)
    _ = try next.prepare()
    let secondSourceSave = Data(repeating: 4, count: fixture.originalSource.count)
    try fixture.writeRole(2, secondSourceSave)
    try reopened.adoptDSDownloadPlaySaves(host: firstHost, source: firstSource)
    let newHost = try #require(reopened.games.first { $0.id == fixture.host.id })
    let newSource = try #require(reopened.games.first { $0.id == fixture.source.id })
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(newSource)) == secondSourceSave)
    try reopened.setDSDownloadPlaySelection(.previous, host: newHost, source: newSource)
    #expect(reopened.games.allSatisfy { $0.dsSaveProfile == firstProfile })
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(firstSource)) == fixture.originalSource)
    try reopened.setDSDownloadPlaySelection(.migrated, host: firstHost, source: firstSource)
    #expect(reopened.games.allSatisfy { $0.dsSaveProfile == newHost.dsSaveProfile })
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(newSource)) == secondSourceSave)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(fixture.host)) == fixture.originalHost)
}

@Test @MainActor
func refusesToRestoreAPairWhenOneGameHasAdoptedAnotherSession() throws {
    let fixture = try DownloadPlayFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    _ = try fixture.work.prepare()
    try fixture.writeRole(1, Data(repeating: 3, count: fixture.originalHost.count))
    try fixture.adopt()
    let host = try #require(fixture.library.games.first { $0.id == fixture.host.id })
    let source = try #require(fixture.library.games.first { $0.id == fixture.source.id })

    let file = fixture.root.appending(path: "Other.nds")
    try Data(repeating: 0x0c, count: 512).write(to: file)
    let imported = try fixture.library.insert([file])
    let other = try #require(imported)
    let workspace = DSDownloadPlaySaves(paths: fixture.paths, host: host, source: other)
    _ = try workspace.prepare()
    try Data(repeating: 4, count: fixture.originalHost.count).write(to: workspace.role(1).appending(path: "Game.sav"))
    try Data(repeating: 5, count: fixture.originalSource.count).write(to: workspace.role(2).appending(path: "Game.sav"))
    try fixture.library.adoptDSDownloadPlaySaves(host: host, source: other)
    let mixed = fixture.library.games

    #expect(fixture.library.dsDownloadPlaySelection(host: host, source: source) == nil)
    #expect(throws: StudioError.self) { try fixture.library.setDSDownloadPlaySelection(.previous, host: host, source: source) }
    #expect(fixture.library.games == mixed)
    try fixture.library.setDSDownloadPlaySelection(.previous, host: host, source: other)
    #expect(fixture.library.dsDownloadPlaySelection(host: host, source: source) == .migrated)
}

@Test @MainActor
func staleLibraryEditCannotOverwritePairedSaveSelection() throws {
    let fixture = try DownloadPlayFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let stale = Library(paths: fixture.paths)
    let staleSettings = Library(paths: fixture.paths)
    _ = try fixture.work.prepare()
    try fixture.writeRole(1, Data(repeating: 3, count: fixture.originalHost.count))
    try fixture.adopt()

    try stale.markPlayed(fixture.host)
    #expect(stale.dsDownloadPlaySelection(host: fixture.host, source: fixture.source) == .migrated)
    #expect(throws: StudioError.self) { try staleSettings.setDSInterpreter(true, for: fixture.host) }
    #expect(staleSettings.dsDownloadPlaySelection(host: fixture.host, source: fixture.source) == .migrated)
    try staleSettings.setDSInterpreter(true, for: fixture.host)
    let reopened = Library(paths: fixture.paths)
    #expect(reopened.dsDownloadPlaySelection(host: fixture.host, source: fixture.source) == .migrated)
    #expect(reopened.games.first { $0.id == fixture.host.id }?.lastPlayed != nil)
    #expect(reopened.games.first { $0.id == fixture.host.id }?.preferredDSInterpreter == true)
}

@MainActor
private struct DownloadPlayFixture {
    let root: URL
    let paths: StudioPaths
    let library: Library
    let host: Game
    let source: Game
    let originalHost = Data(repeating: 1, count: 512)
    let originalSource = Data(repeating: 2, count: 512)

    var work: DSDownloadPlaySaves { DSDownloadPlaySaves(paths: paths, host: host, source: source) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "DSDownloadPlaySaves-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        paths = StudioPaths(data: root.appending(path: "Studio"))
        library = Library(paths: paths)
        let hostROM = root.appending(path: "Host.nds")
        let sourceROM = root.appending(path: "Source.nds")
        try Data(repeating: 0x0a, count: 512).write(to: hostROM)
        try Data(repeating: 0x0b, count: 512).write(to: sourceROM)
        host = try #require(try library.insert([hostROM]))
        source = try #require(try library.insert([sourceROM]))
        try FileManager.default.createDirectory(at: paths.gameDirectory(host), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.gameDirectory(source), withIntermediateDirectories: true)
        try originalHost.write(to: paths.dsBatteryURL(host))
        try originalSource.write(to: paths.dsBatteryURL(source))
    }

    func adopt() throws { try library.adoptDSDownloadPlaySaves(host: host, source: source) }

    func readRole(_ number: Int) throws -> Data {
        try Data(contentsOf: work.role(number).appending(path: "Game.sav"))
    }

    func writeRole(_ number: Int, _ data: Data) throws {
        try data.write(to: work.role(number).appending(path: "Game.sav"), options: .atomic)
    }
}

private final class DownloadPlayArchiveGate: @unchecked Sendable {
    private let lock = NSLock()
    private let resume = DispatchSemaphore(value: 0)
    private var holding = false

    var isHolding: Bool { lock.withLock { holding } }

    func hold() {
        lock.withLock { holding = true }
        _ = resume.wait(timeout: .now() + .seconds(3))
        lock.withLock { holding = false }
    }

    func release() { resume.signal() }
}
