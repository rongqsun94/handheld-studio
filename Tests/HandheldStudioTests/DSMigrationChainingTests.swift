import Foundation
import Testing
@testable import HandheldStudio

@Test @MainActor
func selectsExactDownloadPlayHistoryAcrossRepeatedAdoptions() async throws {
    let fixture = try DSMigrationFixture()
    defer { fixture.remove() }
    let first = try fixture.adoptDownloadPlay(hostByte: 0x45, sourceByte: 0x46)
    let second = try fixture.adoptDownloadPlay(hostByte: 0x55, sourceByte: 0x56)
    #expect(second.previousHostProfile == first.profile && second.previousSourceProfile == first.profile)
    let reopened = Library(paths: fixture.paths)

    let coordinator = StudioCoordinator(library: reopened, runtime: Runtime(paths: fixture.paths),
                                        switchMotion: SwitchMotionSession(), engineOverride: { _ in nil })
    try await coordinator.selectDSDownloadPlaySaves(.previous, host: fixture.gen5, source: fixture.gen4,
                                                    adoption: second, session: DSInfraredSession())
    let firstPair = try fixture.progress(in: reopened)
    #expect(firstPair.gen5.dsSaveProfile == first.profile && firstPair.gen4.dsSaveProfile == first.profile)
    try reopened.setDSDownloadPlaySelection(.previous, host: firstPair.gen5, source: firstPair.gen4, adoption: first)
    let priorPair = try fixture.progress(in: reopened)
    #expect(priorPair.gen5.dsSaveProfile == nil && priorPair.gen4.dsSaveProfile == nil)
    #expect(try fixture.bytes(for: priorPair.gen5) == fixture.originalGen5)
    #expect(try fixture.bytes(for: priorPair.gen4) == fixture.originalGen4)

    try reopened.setDSDownloadPlaySelection(.migrated, host: priorPair.gen5, source: priorPair.gen4, adoption: first)
    let restoredFirstPair = try fixture.progress(in: reopened)
    #expect(try fixture.bytes(for: restoredFirstPair.gen5) == fixture.dsSave(0x45))
    #expect(try fixture.bytes(for: restoredFirstPair.gen4) == fixture.dsSave(0x46))
    try reopened.setDSDownloadPlaySelection(.migrated, host: restoredFirstPair.gen5, source: restoredFirstPair.gen4, adoption: second)
    let restoredSecondPair = try fixture.progress(in: reopened)
    #expect(try fixture.bytes(for: restoredSecondPair.gen5) == fixture.dsSave(0x55))
    #expect(try fixture.bytes(for: restoredSecondPair.gen4) == fixture.dsSave(0x56))
    #expect(try fixture.bytes(for: restoredFirstPair.gen4) == fixture.dsSave(0x46))
    #expect(try fixture.bytes(for: fixture.gen4) == fixture.originalGen4)
    #expect(try fixture.bytes(for: fixture.gen5) == fixture.originalGen5)
}

@Test @MainActor
func adoptsSlot2AndDownloadPlayThenSwitchesAllThreeCartridgesTogether() async throws {
    let fixture = try DSMigrationFixture()
    defer { fixture.remove() }
    let slot2 = try fixture.adoptSlot2()
    let intermediate = try fixture.progress(in: fixture.library)
    let download = try fixture.adoptDownloadPlay(hostByte: 0x63, sourceByte: 0x64)
    #expect(download.previousSourceProfile == slot2.profile)
    let initial = Library(paths: fixture.paths)
    let migrated = try fixture.progress(in: initial)
    #expect(migrated.gen5.dsSaveProfile == download.profile && migrated.gen4.dsSaveProfile == download.profile)
    #expect(migrated.gba.classicSaveProfile == slot2.profile)
    #expect(initial.dsMigrationChain(host: migrated.gen5, source: migrated.gen4, adoption: download)?.selection == .migrated)

    let coordinator = StudioCoordinator(library: initial, runtime: Runtime(paths: fixture.paths),
                                        switchMotion: SwitchMotionSession(), engineOverride: { _ in nil })
    try await coordinator.selectDSMigrationChain(.previous, host: migrated.gen5, source: migrated.gen4,
                                                 adoption: download, session: DSInfraredSession())
    let restored = Library(paths: fixture.paths)
    let previous = try fixture.progress(in: restored)
    #expect(previous.gen5.dsSaveProfile == nil && previous.gen4.dsSaveProfile == nil && previous.gba.classicSaveProfile == nil)
    #expect(restored.dsMigrationChain(host: previous.gen5, source: previous.gen4, adoption: download)?.selection == .previous)
    #expect(try fixture.bytes(for: previous.gen5) == fixture.originalGen5)
    #expect(try fixture.bytes(for: previous.gen4) == fixture.originalGen4)
    #expect(try fixture.bytes(for: previous.gba) == fixture.originalGBA)

    try restored.setDSMigrationChainSelection(.migrated, host: previous.gen5, source: previous.gen4, adoption: download)
    let final = try fixture.progress(in: Library(paths: fixture.paths))
    #expect(final.gen5.dsSaveProfile == download.profile && final.gen4.dsSaveProfile == download.profile)
    #expect(final.gba.classicSaveProfile == slot2.profile)
    #expect(try fixture.bytes(for: final.gen5) == fixture.dsSave(0x63))
    #expect(try fixture.bytes(for: final.gen4) == fixture.dsSave(0x64))
    #expect(try fixture.bytes(for: final.gba) == fixture.gbaSave(0x62))
    #expect(try fixture.bytes(for: intermediate.gen4) == fixture.dsSave(0x61))
    #expect(try fixture.bytes(for: fixture.gen5) == fixture.originalGen5)
    #expect(try fixture.bytes(for: fixture.gen4) == fixture.originalGen4)
    #expect(try fixture.bytes(for: fixture.gba) == fixture.originalGBA)
}

@Test @MainActor
func refusesCombinedSwitchWithLockedMissingOrMixedProfiles() throws {
    let fixture = try DSMigrationFixture()
    defer { fixture.remove() }
    _ = try fixture.adoptSlot2()
    let download = try fixture.adoptDownloadPlay(hostByte: 0x63, sourceByte: 0x64)
    let migrated = try fixture.progress(in: fixture.library)
    let migratedManifest = try Data(contentsOf: fixture.paths.library)

    do {
        let lock = try SaveProfileAccess(fixture.paths.gameDirectory(migrated.gba))
        defer { withExtendedLifetime(lock) {} }
        #expect(throws: (any Error).self) {
            try fixture.library.setDSMigrationChainSelection(.previous, host: migrated.gen5, source: migrated.gen4,
                                                            adoption: download)
        }
    }
    #expect(try Data(contentsOf: fixture.paths.library) == migratedManifest)

    let originalGBA = fixture.paths.classicBatteryURL(fixture.gba)
    try FileManager.default.removeItem(at: originalGBA)
    #expect(throws: (any Error).self) {
        try fixture.library.setDSMigrationChainSelection(.previous, host: migrated.gen5, source: migrated.gen4,
                                                        adoption: download)
    }
    #expect(try Data(contentsOf: fixture.paths.library) == migratedManifest)
    try fixture.originalGBA.write(to: originalGBA)
    #expect(try fixture.bytes(for: migrated.gba) == fixture.gbaSave(0x62))

    try fixture.library.setDSDownloadPlaySelection(.previous, host: migrated.gen5, source: migrated.gen4, adoption: download)
    let intermediate = try fixture.progress(in: fixture.library)
    #expect(intermediate.gen5.dsSaveProfile == nil)
    #expect(intermediate.gen4.dsSaveProfile == download.previousSourceProfile)
    #expect(intermediate.gba.classicSaveProfile == migrated.gba.classicSaveProfile)
    #expect(fixture.library.dsMigrationChain(host: intermediate.gen5, source: intermediate.gen4, adoption: download)?.selection == nil)
    let intermediateManifest = try Data(contentsOf: fixture.paths.library)
    for selection: DSDownloadPlaySelection in [.previous, .migrated] {
        #expect(throws: (any Error).self) {
            try fixture.library.setDSMigrationChainSelection(selection, host: intermediate.gen5, source: intermediate.gen4,
                                                            adoption: download)
        }
    }
    #expect(try Data(contentsOf: fixture.paths.library) == intermediateManifest)
    #expect(try fixture.bytes(for: intermediate.gen4) == fixture.dsSave(0x61))
    #expect(try fixture.bytes(for: intermediate.gba) == fixture.gbaSave(0x62))
    #expect(try fixture.bytes(for: migrated.gen4) == fixture.dsSave(0x64))
}

@MainActor
private struct DSMigrationFixture {
    let root: URL
    let paths: StudioPaths
    let library: Library
    let gen5: Game
    let gen4: Game
    let gba: Game
    let originalGen5 = Data(repeating: 0x15, count: 512 * 1024)
    let originalGen4 = Data(repeating: 0x14, count: 512 * 1024)
    let originalGBA = Data(repeating: 0x13, count: 128 * 1024)

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "MigrationChain-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        paths = StudioPaths(data: root.appending(path: "Studio", directoryHint: .isDirectory))
        library = Library(paths: paths)
        gen5 = try Self.importCartridge(library, in: root, filename: "Generation5.nds", byte: 5)
        gen4 = try Self.importCartridge(library, in: root, filename: "Generation4.nds", byte: 4)
        gba = try Self.importCartridge(library, in: root, filename: "Generation3.gba", byte: 3)
        for (game, bytes) in [(gen5, originalGen5), (gen4, originalGen4), (gba, originalGBA)] {
            let battery = path(for: game)
            try FileManager.default.createDirectory(at: battery.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: battery)
        }
    }

    private static func importCartridge(_ library: Library, in directory: URL, filename: String, byte: UInt8) throws -> Game {
        let file = directory.appending(path: filename)
        try Data(repeating: byte, count: 512).write(to: file)
        return try #require(try library.insert([file]))
    }

    func progress(in library: Library) throws -> (gen5: Game, gen4: Game, gba: Game) {
        let gen5 = try #require(library.games.first { $0.id == self.gen5.id })
        let gen4 = try #require(library.games.first { $0.id == self.gen4.id })
        let gba = try #require(library.games.first { $0.id == self.gba.id })
        return (gen5, gen4, gba)
    }

    func adoptSlot2() throws -> Slot2SaveAdoption {
        let active = try progress(in: library)
        try library.attachManagedSlot2(source: active.gba, to: active.gen4)
        let host = try progress(in: library).gen4
        let cartridge = try #require(host.slot2)
        try dsSave(0x61).write(to: paths.slot2DSSave(host, cartridge: cartridge), options: .atomic)
        try gbaSave(0x62).write(to: paths.slot2Save(host, cartridge: cartridge), options: .atomic)
        try library.adoptSlot2Saves(host: host, source: active.gba)
        return try #require(try progress(in: library).gen4.slot2SaveAdoptions?.last)
    }

    func adoptDownloadPlay(hostByte: UInt8, sourceByte: UInt8) throws -> DSDownloadPlayAdoption {
        let active = try progress(in: library)
        let work = DSDownloadPlaySaves(paths: paths, host: active.gen5, source: active.gen4)
        let hostBattery = work.role(1).appending(path: "Game.sav")
        let sourceBattery = work.role(2).appending(path: "Game.sav")
        do {
            let lock = try work.prepare()
            defer { withExtendedLifetime(lock) {} }
            #expect(try Data(contentsOf: hostBattery) == bytes(for: active.gen5))
            #expect(try Data(contentsOf: sourceBattery) == bytes(for: active.gen4))
            try dsSave(hostByte).write(to: hostBattery, options: .atomic)
            try dsSave(sourceByte).write(to: sourceBattery, options: .atomic)
        }
        try library.adoptDSDownloadPlaySaves(host: active.gen5, source: active.gen4)
        return try #require(try progress(in: library).gen5.dsDownloadPlayAdoptions?.last)
    }

    func bytes(for game: Game) throws -> Data { try Data(contentsOf: path(for: game)) }
    func dsSave(_ byte: UInt8) -> Data { Data(repeating: byte, count: originalGen4.count) }
    func gbaSave(_ byte: UInt8) -> Data { Data(repeating: byte, count: originalGBA.count) }

    private func path(for game: Game) -> URL {
        game.platform == .gba ? paths.classicBatteryURL(game) : paths.dsBatteryURL(game)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
