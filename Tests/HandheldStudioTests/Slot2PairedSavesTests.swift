import Foundation
import Testing
@testable import HandheldStudio

@Test(arguments: [false, true]) @MainActor
func slot2PairedAdoptionIsolatesBothCartridgesAndRestoresThePriorProfiles(hasGBAClock: Bool) throws {
    let fixture = try Slot2PairFixture()
    defer { fixture.remove() }
    let oldDS = fixture.paths.dsBatteryURL(fixture.host)
    let oldGBA = fixture.paths.classicBatteryURL(fixture.source)
    let oldFlash = try Data(contentsOf: oldGBA)
    let clock = hasGBAClock ? Data([0x17, 0x06, 0x02, 0x05, 0x19, 0x14, 0x20, 0x40,
                                   0xf0, 0x01, 0x23, 0x6b, 0, 0, 0, 0]) : nil
    let initialGBA = ClassicBattery.gbaSave(oldFlash, clock: clock)
    try initialGBA.write(to: oldGBA)
    let host = try fixture.attach()
    let cartridge = try #require(host.slot2)
    let workingDS = fixture.paths.slot2DSSave(host, cartridge: cartridge)
    let workingGBA = fixture.paths.slot2Save(host, cartridge: cartridge)
    #expect(try Data(contentsOf: workingDS) == Data(contentsOf: oldDS))
    #expect(try Data(contentsOf: workingGBA) == oldFlash)
    #expect(try Slot2PairedSaves.exportCartridgeSave(paths: fixture.paths, host: host, cartridge: cartridge) == initialGBA)
    try fixture.writeResults(for: host, cartridge: cartridge)
    let expectedGBA = ClassicBattery.gbaSave(try Data(contentsOf: workingGBA), clock: clock)
    #expect(try Slot2PairedSaves.exportCartridgeSave(paths: fixture.paths, host: host, cartridge: cartridge) == expectedGBA)

    try fixture.library.adoptSlot2Saves(host: host, source: fixture.source)
    let reopened = Library(paths: fixture.paths)
    let adoptedHost = try #require(reopened.games.first { $0.id == host.id })
    let adoptedGBA = try #require(reopened.games.first { $0.id == fixture.source.id })
    let adoption = try #require(adoptedHost.slot2SaveAdoptions?.last)
    #expect(adoptedHost.slot2 == nil)
    #expect(adoptedHost.dsSaveProfile == adoption.profile && adoptedGBA.classicSaveProfile == adoption.profile)
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(adoptedHost)) == Data(contentsOf: workingDS))
    #expect(try Data(contentsOf: fixture.paths.classicBatteryURL(adoptedGBA)) == expectedGBA)
    #expect(try Data(contentsOf: oldDS).first == 0x22)
    #expect(try Data(contentsOf: oldGBA) == initialGBA)

    try reopened.selectSlot2Saves(.previous, adoption: adoption, host: adoptedHost, source: adoptedGBA)
    let previousDS = try #require(reopened.games.first { $0.id == host.id })
    let previousGBA = try #require(reopened.games.first { $0.id == fixture.source.id })
    #expect(previousDS.dsSaveProfile == fixture.host.dsSaveProfile)
    #expect(previousGBA.classicSaveProfile == fixture.source.classicSaveProfile)
    let smallerSave = Data(repeating: 0x6d, count: 32 * 1024)
    try smallerSave.write(to: fixture.paths.classicBatteryURL(adoptedGBA))
    try reopened.selectSlot2Saves(.migrated, adoption: adoption, host: previousDS, source: previousGBA)
    let selectedGBA = try #require(reopened.games.first { $0.id == fixture.source.id })
    #expect(try Data(contentsOf: fixture.paths.classicBatteryURL(selectedGBA)) == smallerSave)
}

@Test @MainActor
func slot2PairedAdoptionRejectsOneSidedWritesAndNewerSoloProgress() throws {
    let fixture = try Slot2PairFixture()
    defer { fixture.remove() }
    let host = try fixture.attach()
    let cartridge = try #require(host.slot2)
    let originalLibrary = try Data(contentsOf: fixture.paths.library)
    try Data(repeating: 0x5e, count: 512 * 1024).write(to: fixture.paths.slot2DSSave(host, cartridge: cartridge))
    #expect(throws: (any Error).self) { try fixture.library.adoptSlot2Saves(host: host, source: fixture.source) }
    try fixture.writeResults(for: host, cartridge: cartridge)
    try Data(repeating: 0x55, count: 128 * 1024).write(to: fixture.paths.classicBatteryURL(fixture.source))
    #expect(throws: (any Error).self) { try fixture.library.adoptSlot2Saves(host: host, source: fixture.source) }
    #expect(try Data(contentsOf: fixture.paths.library) == originalLibrary)
    #expect(try Data(contentsOf: fixture.paths.slot2Save(host, cartridge: cartridge)).first == 0x6d)
}

@Test @MainActor
func slot2PairedAdoptionKeepsWorkWhenCommitFailsOrAnotherSessionIsOpen() throws {
    let fixture = try Slot2PairFixture()
    defer { fixture.remove() }
    let host = try fixture.attach()
    let cartridge = try #require(host.slot2)
    try fixture.writeResults(for: host, cartridge: cartridge)
    let storage = Slot2PairedSaves(paths: fixture.paths, host: host, source: fixture.source)
    do {
        let busy = try SaveProfileAccess(fixture.paths.gameDirectory(host))
        defer { withExtendedLifetime(busy) {} }
        #expect(throws: (any Error).self) { try storage.withAdoption(cartridge: cartridge) { _ in } }
    }
    #expect(throws: (any Error).self) {
        try storage.withAdoption(cartridge: cartridge) { _ in throw StudioError("Injected library failure") }
    }
    let gbaRoot = fixture.paths.classicBatteryDirectory(fixture.source).deletingLastPathComponent()
    let dsRoot = fixture.paths.dsBatteryDirectory(host).deletingLastPathComponent()
    #expect(try FileManager.default.contentsOfDirectory(atPath: gbaRoot.path).count == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dsRoot.path).count == 1)
    #expect(try Data(contentsOf: fixture.paths.slot2DSSave(host, cartridge: cartridge)).first == 0x5e)
    #expect(try Data(contentsOf: fixture.paths.slot2Save(host, cartridge: cartridge)).first == 0x6d)
}

@Test @MainActor
func slot2ManualAttachmentPreservesAClockOnImportAndWhenOpeningAnOlderWorkspace() async throws {
    let fixture = try Slot2PairFixture()
    defer { fixture.remove() }
    let external = fixture.root.appending(path: "Desktop.sav")
    let flash = Data(repeating: 0x55, count: ClassicBattery.gbaLinkSize)
    let clock = Data(0..<16)
    let original = flash + clock
    try original.write(to: external)
    let coordinator = fixture.coordinator()
    try await coordinator.updateSlot2(.attach(rom: fixture.source.url, save: external, host: fixture.host))
    let host = try #require(fixture.library.games.first { $0.id == fixture.host.id })
    let cartridge = try #require(host.slot2)
    let working = fixture.paths.slot2Save(host, cartridge: cartridge)
    let storedClock = fixture.paths.slot2Clock(host, cartridge: cartridge)
    #expect(try Data(contentsOf: working) == flash)
    #expect(try Data(contentsOf: storedClock) == clock)

    try FileManager.default.removeItem(at: storedClock)
    try original.write(to: working)
    let exported = fixture.root.appending(path: "Slot-2 copy.sav")
    try await coordinator.exportSlot2Save(for: host, cartridge: cartridge, to: exported)
    #expect(try Data(contentsOf: exported) == original)
    for _ in 0..<2 {
        try Slot2PairedSaves.prepareCartridgeSave(paths: fixture.paths, host: host, cartridge: cartridge)
    }
    #expect(try Data(contentsOf: working) == flash)
    #expect(try Data(contentsOf: external) == original)
    #expect(try Slot2PairedSaves.exportCartridgeSave(paths: fixture.paths, host: host, cartridge: cartridge) == original)
}

@Test(arguments: [false, true]) @MainActor
func slot2AdoptionFromCoordinatorKeepsBothSaveLocksUntilCommit(commit: Bool) async throws {
    let fixture = try Slot2PairFixture()
    defer { fixture.remove() }
    let host = try fixture.attach()
    let cartridge = try #require(host.slot2)
    try fixture.writeResults(for: host, cartridge: cartridge)
    let previousArchive = try Data(contentsOf: fixture.paths.library)
    let gate = MacCoreWorkerGate(holdsQueue: false)
    let persistence = LibraryPersistence(paths: fixture.paths) { bytes, url in
        gate.hold()
        guard commit else { throw CocoaError(.fileWriteUnknown) }
        try bytes.write(to: url, options: .atomic)
    }
    let library = Library(persistence: persistence)
    library.selected = fixture.source.id
    let coordinator = fixture.coordinator(library: library)
    let probe = MainRunLoopProbe()
    defer { probe.stop() }
    let adoption = Task { @MainActor in
        try await coordinator.updateSlot2(.adopt(host: host, source: fixture.source))
    }
    defer { gate.release() }
    try await waitForMacCoreTestCondition("Slot-2 archive write blocked the main run loop") {
        gate.isHoldingWorker && probe.ticks >= 4
    }
    #expect(coordinator.gameTransitionActivity == .updatingSaves)
    await #expect(throws: StudioCoordinator.Issue.busy) {
        try await coordinator.updateSlot2(.eject(host: host))
    }
    await #expect(throws: StudioCoordinator.Issue.busy) { try await coordinator.closeGame() }
    #expect(library.games.first { $0.id == host.id } == host)
    #expect(try Data(contentsOf: fixture.paths.library) == previousArchive)
    #expect(throws: StudioError.self) { try SaveProfileAccess(fixture.paths.gameDirectory(host)) }
    #expect(throws: StudioError.self) { try SaveProfileAccess(fixture.paths.gameDirectory(fixture.source)) }
    #expect(throws: StudioError.self) { try library.markPlayed(host) }

    if commit { adoption.cancel() }
    gate.release()
    if commit {
        try await adoption.value
        let adoptedHost = try #require(library.games.first { $0.id == host.id })
        let adoptedSource = try #require(library.selection)
        let record = try #require(adoptedHost.slot2SaveAdoptions?.last)
        #expect(adoptedHost.slot2 == nil)
        #expect(adoptedHost.dsSaveProfile == record.profile && adoptedSource.classicSaveProfile == record.profile)
        #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(adoptedHost)).first == 0x5e)
        #expect(try Data(contentsOf: fixture.paths.classicBatteryURL(adoptedSource)).first == 0x6d)
    } else {
        await #expect(throws: CocoaError.self) { try await adoption.value }
        #expect(try Data(contentsOf: fixture.paths.library) == previousArchive)
        let dsParent = fixture.paths.dsBatteryDirectory(host).deletingLastPathComponent()
        let gbaParent = fixture.paths.classicBatteryDirectory(fixture.source).deletingLastPathComponent()
        #expect(try FileManager.default.contentsOfDirectory(atPath: dsParent.path).count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: gbaParent.path).count == 1)
        #expect(library.games.first { $0.id == host.id } == host)
    }
    #expect(coordinator.gameTransitionActivity == nil)
    #expect(library.selected == fixture.source.id)
    #expect(try Data(contentsOf: fixture.paths.slot2DSSave(host, cartridge: cartridge)).first == 0x5e)
    #expect(try Data(contentsOf: fixture.paths.slot2Save(host, cartridge: cartridge)).first == 0x6d)
    _ = try SaveProfileAccess(fixture.paths.gameDirectory(host))
    _ = try SaveProfileAccess(fixture.paths.gameDirectory(fixture.source))
}

@Test @MainActor
func slot2BackgroundEjectPreservesNewerAttachmentAndRefreshesSelection() async throws {
    let fixture = try Slot2PairFixture()
    defer { fixture.remove() }
    let coordinator = fixture.coordinator()
    try await coordinator.updateSlot2(.attach(rom: fixture.source.url, save: nil, host: fixture.host))
    let initial = try #require(fixture.library.games.first { $0.id == fixture.host.id })
    fixture.library.selected = initial.id

    let otherWindow = Library(paths: fixture.paths)
    try otherWindow.attachSlot2(rom: fixture.source.url, save: nil, to: initial)
    let replacement = try #require(otherWindow.games.first { $0.id == initial.id })
    #expect(replacement.slot2 != initial.slot2)
    await #expect(throws: Slot2Library.StaleSelection.game) {
        try await coordinator.updateSlot2(.eject(host: initial))
    }
    #expect(RuntimeAlerts.message(for: Slot2Library.StaleSelection.game) == "游戏库中的卡带或单人进度已变更，请重新打开双卡设置。")
    #expect(fixture.library.selection == replacement)
    #expect(Library(paths: fixture.paths).games == otherWindow.games)

    try await coordinator.updateSlot2(.eject(host: replacement))
    #expect(fixture.library.selection?.id == initial.id)
    #expect(fixture.library.selection?.slot2 == nil)
}

@MainActor
private struct Slot2PairFixture {
    let root: URL
    let paths: StudioPaths
    let library: Library
    let host: Game
    let source: Game

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "Slot2PairTest-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        paths = StudioPaths(data: root.appending(path: "Studio", directoryHint: .isDirectory))
        let nds = root.appending(path: "Receiving.nds")
        let gba = root.appending(path: "Source.gba")
        try Data(repeating: 0x11, count: 0x20000).write(to: nds)
        try Data(repeating: 0x33, count: 0x20000).write(to: gba)
        let initial = Library(paths: paths)
        let addedDS = try initial.insert([nds])
        let addedGBA = try initial.insert([gba])
        var dsGame = try #require(addedDS)
        var gbaGame = try #require(addedGBA)
        dsGame.dsSaveProfile = UUID()
        gbaGame.classicSaveProfile = UUID()
        host = dsGame
        source = gbaGame
        try JSONEncoder().encode([host, source]).write(to: paths.library, options: .atomic)
        library = Library(paths: paths)
        try FileManager.default.createDirectory(at: paths.dsBatteryDirectory(host), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.classicBatteryDirectory(source), withIntermediateDirectories: true)
        try Data(repeating: 0x22, count: 512 * 1024).write(to: paths.dsBatteryURL(host))
        try Data(repeating: 0x44, count: 128 * 1024).write(to: paths.classicBatteryURL(source))
    }

    func attach() throws -> Game {
        try library.attachManagedSlot2(source: source, to: host)
        return try #require(library.games.first { $0.id == host.id })
    }

    func coordinator(library: Library? = nil) -> StudioCoordinator {
        StudioCoordinator(library: library ?? self.library, runtime: Runtime(paths: paths),
                          switchMotion: SwitchMotionSession(), engineOverride: { _ in nil })
    }

    func writeResults(for game: Game, cartridge: Slot2Cartridge) throws {
        try Data(repeating: 0x5e, count: 512 * 1024).write(to: paths.slot2DSSave(game, cartridge: cartridge))
        try Data(repeating: 0x6d, count: 128 * 1024).write(to: paths.slot2Save(game, cartridge: cartridge))
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
