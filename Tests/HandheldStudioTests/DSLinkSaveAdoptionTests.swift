import Foundation
import Testing
@testable import HandheldStudio

@Test @MainActor
func dsLinkAdoptsOrderedPlayersTogetherAndReopensBothSoloSaveHistories() throws {
    let fixture = try DSLinkAdoptionFixture()
    defer { fixture.remove() }
    let round: URL
    do {
        let link = try fixture.workspace.prepare(.fresh)
        try fixture.linkedFirst.write(to: link.role(1).appending(path: "Game.sav"), options: .atomic)
        try fixture.linkedSecond.write(to: link.role(2).appending(path: "Game.sav"), options: .atomic)
        try link.commit(saveSizes: [512, 512])
        round = try fixture.workspace.selectedDirectory()
    }
    #expect(round != fixture.workspace.directory)
    try fixture.library.adoptDSLinkSaves(first: fixture.first, second: fixture.second, sides: [.player2, .player1])

    let reopened = Library(paths: fixture.paths)
    let first = try #require(reopened.games.first { $0.id == fixture.first.id })
    let second = try #require(reopened.games.first { $0.id == fixture.second.id })
    let adoption = try #require(first.dsLinkSaveAdoptions?.last)
    #expect(adoption.participants.map(\.side) == [.player1, .player2])
    #expect(adoption.selection(first: first, second: second) == .adopted)
    #expect(adoption.selection(first: second, second: first) == nil)
    #expect(first.dsSaveProfile == second.dsSaveProfile)
    #expect(try fixture.readSolo(first) == fixture.linkedFirst)
    #expect(try fixture.readSolo(second) == fixture.linkedSecond)
    #expect(try fixture.readSolo(fixture.first) == fixture.originalFirst)
    #expect(try fixture.readSolo(fixture.second) == fixture.originalSecond)

    let afterMoreSoloPlay = Data(repeating: 0x57, count: 512)
    try afterMoreSoloPlay.write(to: fixture.paths.dsBatteryURL(first), options: .atomic)
    try reopened.selectDSLinkSaves(.previous, first: first, second: second, adoption: adoption)
    let priorFirst = try #require(reopened.games.first { $0.id == first.id })
    let priorSecond = try #require(reopened.games.first { $0.id == second.id })
    #expect(adoption.selection(first: priorFirst, second: priorSecond) == .previous)
    #expect(try fixture.readSolo(priorFirst) == fixture.originalFirst)
    #expect(try fixture.readSolo(priorSecond) == fixture.originalSecond)

    try reopened.selectDSLinkSaves(.adopted, first: priorFirst, second: priorSecond, adoption: adoption)
    let chosenFirst = try #require(reopened.games.first { $0.id == first.id })
    let chosenSecond = try #require(reopened.games.first { $0.id == second.id })
    #expect(adoption.selection(first: chosenFirst, second: chosenSecond) == .adopted)
    #expect(try fixture.readSolo(chosenFirst) == afterMoreSoloPlay)
    #expect(try fixture.readSolo(chosenSecond) == fixture.linkedSecond)
    #expect(try fixture.readLinked(1, in: round) == fixture.linkedFirst)
    #expect(try fixture.readLinked(2, in: round) == fixture.linkedSecond)
}

@Test @MainActor
func dsLinkRefusesActiveConflictingOrChangedSavesAndRollsBackFailedPublication() throws {
    let fixture = try DSLinkAdoptionFixture()
    defer { fixture.remove() }
    let round = try fixture.writeRound()
    try fixture.writeLinked(1, in: round, bytes: fixture.linkedFirst)
    try fixture.writeLinked(2, in: round, bytes: Data(repeating: 0x69, count: 8 * 1024))
    #expect(throws: (any Error).self) {
        try fixture.library.adoptDSLinkSaves(first: fixture.first, second: fixture.second, sides: [.player1, .player2])
    }
    try fixture.writeLinked(2, in: round, bytes: fixture.linkedSecond)

    do {
        let active = try fixture.workspace.lockWorkspace()
        defer { withExtendedLifetime(active) {} }
        #expect(throws: (any Error).self) {
            try fixture.library.adoptDSLinkSaves(first: fixture.first, second: fixture.second, sides: [.player1])
        }
    }
    do {
        let active = try SaveProfileAccess(fixture.workspace.role(2, in: round))
        defer { withExtendedLifetime(active) {} }
        #expect(throws: (any Error).self) {
            try fixture.library.adoptDSLinkSaves(first: fixture.first, second: fixture.second, sides: [.player1])
        }
    }
    #expect(fixture.library.games.allSatisfy { $0.dsSaveProfile == nil && $0.dsLinkSaveAdoptions == nil })

    struct PublicationFailed: Error {}
    let store = DSLinkSoloSaves(paths: fixture.paths, first: fixture.first, second: fixture.second)
    var staged: [URL] = []
    #expect(throws: PublicationFailed.self) {
        try store.withAdoptableProfiles(sides: [.player1, .player2]) { adoption in
            staged = [fixture.first, fixture.second].map { original in
                var game = original
                game.dsSaveProfile = adoption.profile
                return fixture.paths.dsBatteryURL(game)
            }
            #expect(staged.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
            throw PublicationFailed()
        }
    }
    #expect(staged.count == 2 && staged.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    #expect(try fixture.readSolo(fixture.first) == fixture.originalFirst)
    #expect(try fixture.readSolo(fixture.second) == fixture.originalSecond)

    try Data(repeating: 0x43, count: 512).write(to: fixture.second.url, options: .atomic)
    #expect(throws: (any Error).self) {
        try fixture.library.adoptDSLinkSaves(first: fixture.first, second: fixture.second, sides: [.player1])
    }
}

@Test @MainActor
func dsLinkSameGameCanAdoptOnlyTheChosenSeatAndRestoreItsOriginalSave() throws {
    let fixture = try DSLinkAdoptionFixture()
    defer { fixture.remove() }
    let round = try fixture.writeRound(second: fixture.first)
    try fixture.writeLinked(1, in: round, bytes: fixture.linkedFirst)
    try fixture.writeLinked(2, in: round, bytes: fixture.linkedSecond)
    #expect(throws: (any Error).self) {
        try fixture.library.adoptDSLinkSaves(first: fixture.first, second: fixture.first, sides: [.player1, .player2])
    }
    try fixture.library.adoptDSLinkSaves(first: fixture.first, second: fixture.first, sides: [.player2])
    let game = try #require(fixture.library.games.first { $0.id == fixture.first.id })
    let adoption = try #require(game.dsLinkSaveAdoptions?.last)
    #expect(adoption.participants.map(\.side) == [.player2])
    #expect(try fixture.readSolo(game) == fixture.linkedSecond)
    try fixture.library.selectDSLinkSaves(.previous, first: game, second: game, adoption: adoption)
    let restored = try #require(fixture.library.games.first { $0.id == game.id })
    #expect(restored.dsSaveProfile == nil)
    #expect(try fixture.readSolo(restored) == fixture.originalFirst)
    #expect(try fixture.readSolo(fixture.second) == fixture.originalSecond)
}

@Test @MainActor
func dsLinkCanAdoptANewSaveOnlyAfterTheNativeBatterySizeIsRecorded() throws {
    let fixture = try DSLinkAdoptionFixture()
    defer { fixture.remove() }
    try FileManager.default.removeItem(at: fixture.paths.dsBatteryURL(fixture.second))
    let round = try fixture.writeRound(secondSeed: false)
    try fixture.writeLinked(2, in: round, bytes: fixture.linkedSecond)
    #expect(throws: (any Error).self) {
        try fixture.library.adoptDSLinkSaves(first: fixture.first, second: fixture.second, sides: [.player2])
    }
    #expect(throws: (any Error).self) { try DSLinkSaveBaseline.recordSaveSizes([8 * 1024, 512], in: round) }
    try DSLinkSaveBaseline.recordSaveSizes([512, 512], in: round)
    try fixture.library.adoptDSLinkSaves(first: fixture.first, second: fixture.second, sides: [.player2])
    let host = try #require(fixture.library.games.first { $0.id == fixture.first.id })
    let guest = try #require(fixture.library.games.first { $0.id == fixture.second.id })
    let adoption = try #require(host.dsLinkSaveAdoptions?.last)
    #expect(try fixture.readSolo(guest) == fixture.linkedSecond)
    try fixture.library.selectDSLinkSaves(.previous, first: host, second: guest, adoption: adoption)
    #expect(!FileManager.default.fileExists(atPath: fixture.paths.dsBatteryURL(fixture.second).path))
    #expect(try fixture.readSolo(fixture.first) == fixture.originalFirst)
}

@Test(.enabled(if: (try? StudioPaths().core(Slot2Cartridge.saveCore)) != nil)) @MainActor
func dsLinkDoesNotReplaceASelectedManagedSlot2Session() throws {
    let fixture = try DSLinkAdoptionFixture()
    defer { fixture.remove() }
    let round = try fixture.writeRound()
    try fixture.writeLinked(1, in: round, bytes: fixture.linkedFirst)
    try fixture.writeLinked(2, in: round, bytes: fixture.linkedSecond)
    let gbaFile = fixture.root.appending(path: "GBA.gba")
    try Data(repeating: 0x13, count: 512).write(to: gbaFile)
    let gba = try #require(try fixture.library.insert([gbaFile]))
    try FileManager.default.createDirectory(at: fixture.paths.gameDirectory(gba), withIntermediateDirectories: true)
    try Data(repeating: 0x14, count: 32 * 1024).write(to: fixture.paths.classicBatteryURL(gba))
    try fixture.library.attachManagedSlot2(source: gba, to: fixture.first)
    let stale = try #require(fixture.library.games.first { $0.id == fixture.first.id })
    try fixture.library.validateDSLinkSoloSelection(first: stale, second: fixture.second)
    try fixture.library.attachManagedSlot2(source: gba, to: stale)
    #expect(throws: (any Error).self) {
        try fixture.library.validateDSLinkSoloSelection(first: stale, second: fixture.second)
    }

    #expect(throws: (any Error).self) {
        try fixture.library.adoptDSLinkSaves(first: fixture.first, second: fixture.second, sides: [.player1, .player2])
    }
    try fixture.library.adoptDSLinkSaves(first: fixture.first, second: fixture.second, sides: [.player2])
    let first = try #require(fixture.library.games.first { $0.id == fixture.first.id })
    let second = try #require(fixture.library.games.first { $0.id == fixture.second.id })
    #expect(first.slot2?.pair?.sourceID == gba.id)
    #expect(first.dsSaveProfile == nil)
    #expect(try fixture.readSolo(second) == fixture.linkedSecond)

    let adoption = try #require(first.dsLinkSaveAdoptions?.last)
    try fixture.library.attachManagedSlot2(source: gba, to: second)
    #expect(throws: (any Error).self) {
        try fixture.library.selectDSLinkSaves(.previous, first: first, second: second, adoption: adoption)
    }
    #expect(try fixture.readSolo(second) == fixture.linkedSecond)
}

@MainActor
private struct DSLinkAdoptionFixture {
    let root: URL
    let paths: StudioPaths
    let library: Library
    let first: Game
    let second: Game
    let originalFirst = Data(repeating: 0x12, count: 512)
    let originalSecond = Data(repeating: 0x23, count: 512)
    let linkedFirst = Data(repeating: 0x31, count: 512)
    let linkedSecond = Data(repeating: 0x42, count: 512)

    var workspace: DSLinkSaveProfiles { .init(paths: paths, first: first, second: second) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "DSLinkAdoption-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        paths = StudioPaths(data: root.appending(path: "Studio"))
        library = Library(paths: paths)
        let firstROM = root.appending(path: "First.nds")
        let secondROM = root.appending(path: "Second.nds")
        try Data(repeating: 0x0a, count: 512).write(to: firstROM)
        try Data(repeating: 0x0b, count: 512).write(to: secondROM)
        first = try #require(try library.insert([firstROM]))
        second = try #require(try library.insert([secondROM]))
        for (game, battery) in [(first, originalFirst), (second, originalSecond)] {
            try FileManager.default.createDirectory(at: paths.gameDirectory(game), withIntermediateDirectories: true)
            try battery.write(to: paths.dsBatteryURL(game))
        }
    }

    func writeRound(second override: Game? = nil, secondSeed: Bool = true) throws -> URL {
        let opponent = override ?? second
        let pair = DSLinkSaveProfiles(paths: paths, first: first, second: opponent)
        for role in 1...2 {
            try FileManager.default.createDirectory(at: pair.role(role, in: pair.directory), withIntermediateDirectories: true)
        }
        let baseline = try DSLinkSaveBaseline.capture(games: [first, opponent],
                            batteries: [originalFirst, secondSeed ? readSolo(opponent) : nil])
        try baseline.write(in: pair.directory)
        return pair.directory
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func readSolo(_ game: Game) throws -> Data { try Data(contentsOf: paths.dsBatteryURL(game)) }

    func readLinked(_ role: Int, in round: URL) throws -> Data {
        try Data(contentsOf: workspace.role(role, in: round).appending(path: "Game.sav"))
    }

    func writeLinked(_ role: Int, in round: URL, bytes: Data) throws {
        try bytes.write(to: workspace.role(role, in: round).appending(path: "Game.sav"), options: .atomic)
    }
}
