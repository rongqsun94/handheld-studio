import Foundation
import Testing
@testable import HandheldStudio

@Test
func dsLinkRefreshPublishesBothPlayersOnlyAfterReadyAndPreservesEarlierRounds() throws {
    let fixture = try DSLinkRoundFixture()
    defer { fixture.remove() }
    let pair = fixture.pair
    let originals = [fixture.save(0x31), fixture.save(0x42)]
    let solo = [fixture.save(0x57), fixture.save(0x68)]
    let systemFile = "System/Existing firmware settings"
    try fixture.seedSolo(solo)
    do {
        let running = try pair.prepare()
        #expect(!running.requiresPreparedSaves)
        for (index, original) in originals.enumerated() {
            try original.write(to: running.role(index + 1).appending(path: "Game.sav"))
        }
        let firmware = running.role(1).appending(path: systemFile)
        try FileManager.default.createDirectory(at: firmware.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0x4d]).write(to: firmware)
        #expect(try pair.status().needsLegacyVerification)
        #expect(try pair.status().availableSides.isEmpty)
        try running.commit(saveSizes: originals.map(\.count))
        #expect(!(try pair.status().needsLegacyVerification))
        _ = withExtendedLifetime(running) {
            #expect(throws: StudioError.self) { _ = try pair.prepare(.fresh) }
        }
    }

    do {
        let stage = try pair.prepare(.fresh) {
            for game in [pair.first, pair.second] {
                #expect(throws: StudioError.self) { _ = try SaveProfileAccess(fixture.paths.gameDirectory(game)) }
            }
        }
        #expect(stage.requiresPreparedSaves)
        #expect(try pair.status().active.id == .legacy)
        #expect(try pair.status().previous.isEmpty)
        #expect(try fixture.readBoth(stage.role(_:)) == solo)
        #expect(try Data(contentsOf: stage.role(1).appending(path: systemFile)) == Data([0x4d]))
        #expect(throws: StudioError.self) { try stage.commit(saveSizes: [solo[0].count, 8192]) }
        #expect(try pair.status().active.id == .legacy)
        let tentative = stage.role(1).deletingLastPathComponent()
        stage.discard()
        #expect(!FileManager.default.fileExists(atPath: tentative.path))
    }

    let freshID: DSLinkSaveProfiles.Round.ID
    do {
        let stage = try pair.prepare(.fresh)
        try stage.commit(saveSizes: solo.map(\.count))
        freshID = try pair.status().active.id
        #expect(freshID != .legacy)
        #expect(try pair.status().availableSides == [.player1, .player2])
        #expect(try pair.status().previous.map(\.id) == [.legacy])
        stage.discard()
        #expect(try fixture.readBoth(stage.role(_:)) == solo)
    }

    do {
        let restored = try pair.prepare(.restore(.legacy))
        #expect(try fixture.readBoth(restored.role(_:)) == originals)
        #expect(try pair.status().active.id == freshID)
        try fixture.save(0x90).write(to: restored.role(2).appending(path: "Game.sav"))
        try restored.commit(saveSizes: originals.map(\.count))
        #expect(try pair.status().active.id != freshID)
        #expect(try pair.status().previous.map(\.id) == [freshID, .legacy])
        #expect(try fixture.readBoth { pair.role($0, in: pair.directory) } == originals)
    }
}

@Test
func dsLinkFreshSameGameLocksSoloOnceAndSupportsMissingSaves() throws {
    let fixture = try DSLinkRoundFixture()
    defer { fixture.remove() }
    let sameGame = DSLinkSaveProfiles(paths: fixture.paths, first: fixture.pair.first, second: fixture.pair.first)
    let root = fixture.paths.gameDirectory(sameGame.first)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    do {
        let soloInUse = try SaveProfileAccess(root)
        _ = withExtendedLifetime(soloInUse) {
            #expect(throws: StudioError.self) { _ = try sameGame.prepare(.fresh) }
        }
    }
    let fresh = try sameGame.prepare(.fresh)
    #expect(fresh.requiresPreparedSaves)
    for role in 1...2 {
        #expect(!FileManager.default.fileExists(atPath: fresh.role(role).appending(path: "Game.sav").path))
    }
    try fresh.commit(saveSizes: [512, 512])
    #expect(try sameGame.status().availableSides.isEmpty)
    #expect(try sameGame.status().previous.isEmpty)
}

@Test
func dsLinkFreshUsesTheActiveSlot2PairDSProgress() throws {
    let fixture = try DSLinkRoundFixture()
    defer { fixture.remove() }
    var first = fixture.pair.first
    let pairedSave = fixture.save(0x4d)
    let expectedSolo = [fixture.save(0x31), fixture.save(0x42)]
    try fixture.seedSolo(expectedSolo)
    let seed = Slot2PairSeed(sourceID: UUID(), dsProfile: nil, gbaProfile: nil,
                            dsROM: "ds", gbaROM: "gba", dsSave: .init(expectedSolo[0]),
                            gbaSave: .init(Data()), gbaClock: nil)
    let cartridge = Slot2Cartridge(id: UUID(), rom: fixture.root.appending(path: "Previous.gba"),
                                   hasSave: true, pair: seed)
    first.slot2 = cartridge
    let active = fixture.paths.slot2DSSave(first, cartridge: cartridge)
    try FileManager.default.createDirectory(at: active.deletingLastPathComponent(), withIntermediateDirectories: true)
    try pairedSave.write(to: active)
    let pair = DSLinkSaveProfiles(paths: fixture.paths, first: first, second: fixture.pair.second)
    let stage = try pair.prepare(.fresh)
    #expect(try fixture.readBoth(stage.role(_:)) == [pairedSave, expectedSolo[1]])
    #expect(try Data(contentsOf: fixture.paths.dsBatteryURL(first)) == expectedSolo[0])
    stage.discard()
}

private struct DSLinkRoundFixture {
    let root: URL
    let paths: StudioPaths
    let pair: DSLinkSaveProfiles

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "ds-link-round-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        paths = StudioPaths(data: root)
        let first = root.appending(path: "First.nds")
        let second = root.appending(path: "Second.nds")
        try Data([0x31]).write(to: first)
        try Data([0x42]).write(to: second)
        pair = DSLinkSaveProfiles(paths: paths, first: Game(id: UUID(), url: first, platform: .ds),
                                 second: Game(id: UUID(), url: second, platform: .ds))
    }

    func save(_ marker: UInt8) -> Data { Data(repeating: marker, count: 512) }

    func seedSolo(_ batteries: [Data]) throws {
        for (game, battery) in zip([pair.first, pair.second], batteries) {
            let url = paths.dsBatteryURL(game)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try battery.write(to: url)
        }
    }

    func readBoth(_ paths: (Int) -> URL) throws -> [Data] {
        try (1...2).map { try Data(contentsOf: paths($0).appending(path: "Game.sav")) }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
