import Foundation
import Testing
@testable import HandheldStudio

@Test @MainActor
func cableSaveAdoptionPublishesBothGamesAndSwitchesTheirProgressTogether() throws {
    let fixture = try CableSaveFixture()
    defer { fixture.remove() }
    let (first, second) = try fixture.games()
    let work = try fixture.link(first, second, firstByte: 0xa6, secondByte: 0x47)
    let battery = fixture.paths.classicBatteryURL(first)
    let old = Data(repeating: 0x35, count: 8192)
    let clock = battery.deletingLastPathComponent().appending(path: "Clock.rtc")
    try old.write(to: battery)
    try Data(repeating: 0x12, count: 48).write(to: clock)

    try fixture.library.adoptCableSaves(first: first, second: second, sides: [.player1, .player2],
                                       expectedSizes: [.player1: 8192, .player2: 8192])
    let reopened = Library(paths: fixture.paths)
    let adoptedFirst = try #require(reopened.games.first { $0.id == first.id })
    let adoptedSecond = try #require(reopened.games.first { $0.id == second.id })
    #expect(adoptedFirst.classicSaveProfile != nil)
    #expect(adoptedFirst.classicSaveProfile == adoptedSecond.classicSaveProfile)
    #expect(try Data(contentsOf: fixture.paths.classicBatteryURL(adoptedFirst)).first == 0xa6)
    #expect(try Data(contentsOf: fixture.paths.classicBatteryURL(adoptedSecond)).first == 0x47)
    #expect(try Data(contentsOf: battery) == old)
    #expect(try Data(contentsOf: clock) == Data(repeating: 0x12, count: 48))
    #expect(try Data(contentsOf: work.appending(path: "Player 1.sav")).first == 0xa6)

    try reopened.selectCableSaves(.previous, first: adoptedFirst, second: adoptedSecond)
    let previousFirst = try #require(reopened.games.first { $0.id == first.id })
    let previousSecond = try #require(reopened.games.first { $0.id == second.id })
    #expect(previousFirst.classicSaveProfile == nil && previousSecond.classicSaveProfile == nil)
    #expect(try Data(contentsOf: fixture.paths.classicBatteryURL(previousFirst)) == old)
    #expect(!FileManager.default.fileExists(atPath: fixture.paths.classicBatteryURL(previousSecond).path))
    try reopened.selectCableSaves(.adopted, first: previousFirst, second: previousSecond)
    #expect(reopened.games.allSatisfy { $0.classicSaveProfile == adoptedFirst.classicSaveProfile })
}

@Test @MainActor
func cableSaveAdoptionRejectsBusySessionsAndRollsBackFailedPublication() throws {
    let fixture = try CableSaveFixture()
    defer { fixture.remove() }
    let (first, second) = try fixture.games()
    let directory = try fixture.link(first, second, firstByte: 1, secondByte: 2)
    let work = CableLinkSaves(paths: fixture.paths, cable: .gameBoy, first: first, second: second)
    let sizes: [CableSaveSide: Int] = [.player1: 8192, .player2: 8192]
    do {
        let lock = try SaveProfileAccess(directory)
        defer { withExtendedLifetime(lock) {} }
        #expect(throws: (any Error).self) {
            try fixture.library.adoptCableSaves(first: first, second: second, sides: [.player1, .player2], expectedSizes: sizes)
        }
    }
    #expect(throws: (any Error).self) {
        try work.withAdoptableProfiles(sides: [.player1, .player2], expectedSizes: sizes) { _ in
            throw StudioError("Injected publication failure")
        }
    }
    for game in [first, second] {
        let profiles = fixture.paths.gameDirectory(game).appending(path: "Cable Save Profiles")
        #expect(try FileManager.default.contentsOfDirectory(atPath: profiles.path).isEmpty)
    }
    #expect(fixture.library.games.allSatisfy { $0.classicSaveProfile == nil })
}

@Test @MainActor
func cableSaveAdoptionRequiresOneExplicitSideForTheSameGame() throws {
    let fixture = try CableSaveFixture()
    defer { fixture.remove() }
    let (first, _) = try fixture.games()
    _ = try fixture.link(first, first, firstByte: 1, secondByte: 2)
    let sizes: [CableSaveSide: Int] = [.player1: 8192, .player2: 8192]
    #expect(throws: (any Error).self) {
        try fixture.library.adoptCableSaves(first: first, second: first, sides: [.player1, .player2], expectedSizes: sizes)
    }
    try fixture.library.adoptCableSaves(first: first, second: first, sides: [.player2], expectedSizes: sizes)
    let adopted = try #require(fixture.library.games.first { $0.id == first.id })
    #expect(try Data(contentsOf: fixture.paths.classicBatteryURL(adopted)).first == 2)
    #expect(adopted.cableSaveAdoptions?.last?.participants.map(\.side) == [.player2])
}

@MainActor
private struct CableSaveFixture {
    let root: URL
    let paths: StudioPaths
    let library: Library

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "CableSaveTest-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        paths = StudioPaths(data: root.appending(path: "Studio", directoryHint: .isDirectory))
        library = Library(paths: paths)
    }

    func games() throws -> (Game, Game) {
        let first = root.appending(path: "First.gb")
        let second = root.appending(path: "Second.gbc")
        try Data(repeating: 1, count: 32 * 1024).write(to: first)
        try Data(repeating: 2, count: 32 * 1024).write(to: second)
        let firstGame = try library.insert([first])
        let secondGame = try library.insert([second])
        return try (#require(firstGame), #require(secondGame))
    }

    func link(_ first: Game, _ second: Game, firstByte: UInt8, secondByte: UInt8) throws -> URL {
        let work = paths.linkDirectory(.gameBoy, first, with: second)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.gameDirectory(second), withIntermediateDirectories: true)
        try Data(repeating: firstByte, count: 8192).write(to: work.appending(path: "Player 1.sav"))
        try Data(repeating: secondByte, count: 8192).write(to: work.appending(path: "Player 2.sav"))
        return work
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
