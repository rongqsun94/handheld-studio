import Foundation
import Testing
@testable import ModernPlatforms

@Test
func ryubingWirelessContentAppliesVerifiedChoicesAndRestoresEachLocalProfile() throws {
    let fixture = try RyubingContentFixture()
    defer { fixture.remove() }
    let update = try fixture.registerUpdate([.updateMeta])
    let dlc = try fixture.registerDLC()
    let local = Data(#"{"selected":"/local/Older.nsp","paths":["/local/Older.nsp"]}"#.utf8)
    let first = try fixture.write(local, to: fixture.playerFile(1, "updates.json"))
    let untouched = try fixture.write(local, to: fixture.playerFile(2, "updates.json"))
    let save = try fixture.write(Data("existing session save".utf8), to: fixture.players[0].appending(path: "bis/user/save/Game.sav"))
    let other = try fixture.write(local, to: fixture.players[0].appending(path: "games/0100000012ab4000/updates.json"))
    let soloUpdate = try Data(contentsOf: fixture.soloFile("updates.json"))
    let soloDLC = try Data(contentsOf: fixture.soloFile("dlc.json"))

    let session = try #require(try fixture.prepare(RyubingWirelessContent(first: true, second: false)))
    #expect(session.selections == [.init(update: .package(update.lastPathComponent), dlc: .entries(1)), nil])
    let selection = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: first)) as? [String: Any])
    #expect(selection["selected"] as? String == update.path)
    #expect(selection["paths"] as? [String] == [update.path])
    let dlcDocument = fixture.playerFile(1, "dlc.json")
    let loadedDLC = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: dlcDocument)) as? [[String: Any]])
    #expect(loadedDLC.count == 1)
    #expect(loadedDLC.first?["path"] as? String == dlc.path)
    let entries = try #require(loadedDLC.first?["dlc_nca_list"] as? [[String: Any]])
    #expect(entries.count == 1 && entries.first?["path"] as? String == "/0.nca")
    #expect(try Data(contentsOf: untouched) == local)
    #expect(try Data(contentsOf: other) == local)
    #expect(try Data(contentsOf: save) == Data("existing session save".utf8))
    #expect(try Data(contentsOf: fixture.soloFile("updates.json")) == soloUpdate)
    #expect(try Data(contentsOf: fixture.soloFile("dlc.json")) == soloDLC)

    try session.restore()
    #expect(try Data(contentsOf: first) == local)
    #expect(!FileManager.default.fileExists(atPath: dlcDocument.path))
    #expect(try Data(contentsOf: untouched) == local)
    #expect(!FileManager.default.fileExists(atPath: fixture.journal.path))
}

@Test
func ryubingWirelessContentRejectsIncorrectOrMissingPackBeforeChangingProfiles() throws {
    let fixture = try RyubingContentFixture()
    defer { fixture.remove() }
    let previous = Data("local selection".utf8)
    let local = try fixture.write(previous, to: fixture.playerFile(1, "updates.json"))
    let alternateBase = try fixture.registerUpdate([.baseProgram, .baseMeta])
    #expect(throws: RyubingWirelessContentOverlay.Issue.unrelatedPackage(alternateBase.lastPathComponent)) {
        try fixture.prepare(RyubingWirelessContent())
    }
    let mixedPatch = try fixture.registerUpdate([.baseProgram, .updateMeta, .otherMeta])
    #expect(throws: RyubingWirelessContentOverlay.Issue.unrelatedPackage(mixedPatch.lastPathComponent)) {
        try fixture.prepare(RyubingWirelessContent())
    }
    let missing = try fixture.registerUpdate([.updateProgram, .updateMeta])
    try FileManager.default.removeItem(at: missing)
    #expect(throws: RyubingWirelessContentOverlay.Issue.missingPackage(missing.lastPathComponent)) {
        try fixture.prepare(RyubingWirelessContent())
    }
    let relative = Data(#"{"selected":"relative/update.nsp","paths":["relative/update.nsp"]}"#.utf8)
    try fixture.write(relative, to: fixture.soloFile("updates.json"))
    #expect(throws: RyubingWirelessContentOverlay.Issue.invalidContentPath) {
        try fixture.prepare(RyubingWirelessContent())
    }
    try FileManager.default.removeItem(at: fixture.soloFile("updates.json"))
    _ = try fixture.registerDLC(member: "/missing.nca")
    #expect(throws: RyubingWirelessContentOverlay.Issue.unrelatedPackage("Orchard.nsp")) {
        try fixture.prepare(RyubingWirelessContent())
    }
    #expect(try Data(contentsOf: local) == previous)
    #expect(!FileManager.default.fileExists(atPath: fixture.journal.path))
}

@Test
func ryubingWirelessContentRecoversInterruptedOverlayWhenFollowingIsOff() throws {
    let fixture = try RyubingContentFixture()
    defer { fixture.remove() }
    let previous = Data(#"[{"path":"/local/addon.nsp","dlc_nca_list":[]}]"#.utf8)
    let localDLC = try fixture.write(previous, to: fixture.playerFile(2, "dlc.json"))
    _ = try fixture.registerUpdate([.baseProgram, .updateMeta])
    _ = try fixture.registerDLC()
    _ = try #require(try fixture.prepare(RyubingWirelessContent()))
    #expect(FileManager.default.fileExists(atPath: fixture.journal.path))
    // Opening the next session under the existing profile lease performs the recovery.
    #expect(try fixture.prepare(nil) == nil)
    #expect(try Data(contentsOf: localDLC) == previous)
    #expect(!FileManager.default.fileExists(atPath: fixture.playerFile(1, "updates.json").path))
    #expect(!FileManager.default.fileExists(atPath: fixture.playerFile(2, "updates.json").path))
    #expect(!FileManager.default.fileExists(atPath: fixture.journal.path))
}

private struct RyubingContentFixture {
    let fixture: SwitchIdentificationFixture
    let game: URL
    var home: URL { fixture.folder.appending(path: "home", directoryHint: .isDirectory) }
    var solo: URL { home.appending(path: "Library/Application Support/Ryujinx", directoryHint: .isDirectory) }
    var pair: URL { fixture.folder.appending(path: "Pair", directoryHint: .isDirectory) }
    var players: [URL] { (1...2).map { pair.appending(path: "Player \($0)", directoryHint: .isDirectory) } }
    var journal: URL { pair.appending(path: ".ryubing-content-restore.json") }
    let title = "0100000012ab2000"

    init() throws {
        fixture = try SwitchIdentificationFixture()
        game = try fixture.package([.baseProgram, .baseMeta])
        for player in players {
            try FileManager.default.createDirectory(at: player, withIntermediateDirectories: true)
        }
        try write(Data(contentsOf: fixture.keys), to: solo.appending(path: "system/prod.keys"))
    }

    func remove() { fixture.remove() }
    func soloFile(_ name: String) -> URL { solo.appending(path: "games/\(title)/\(name)") }
    func playerFile(_ number: Int, _ name: String) -> URL { players[number - 1].appending(path: "games/\(title)/\(name)") }

    func prepare(_ following: RyubingWirelessContent?) throws -> RyubingWirelessContentSession? {
        try RyubingWirelessProfiles.prepareContent(games: [game, game], players: players, root: pair,
            application: fixture.folder.appending(path: "Ryujinx.app"), following: following, environment: [:], home: home)
    }

    func registerUpdate(_ headers: [SwitchIdentificationFixture.Header]) throws -> URL {
        let package = try fixture.package(headers).resolvingSymlinksInPath()
        let json = try JSONSerialization.data(withJSONObject: ["selected": package.path, "paths": ["/ignored/missing.nsp", package.path]])
        try write(json, to: soloFile("updates.json"))
        return package
    }

    func registerDLC(member: String = "/0.nca") throws -> URL {
        let package = fixture.folder.appending(path: "Orchard.nsp").resolvingSymlinksInPath()
        try SwitchIdentificationFixture.package([("0.nca", SwitchIdentificationFixture.Header.addOnData.data)]).write(to: package)
        let active: [String: Any] = ["path": member, "title_id": NSNumber(value: UInt64(0x0100000012AB3001)), "is_enabled": true]
        let disabled: [String: Any] = ["path": "/ignored.nca", "title_id": 0, "is_enabled": false]
        let contents: [[String: Any]] = [["path": package.path, "dlc_nca_list": [active]],
                                         ["path": "/ignored/missing.nsp", "dlc_nca_list": [disabled]]]
        try write(JSONSerialization.data(withJSONObject: contents), to: soloFile("dlc.json"))
        return package
    }

    @discardableResult
    func write(_ bytes: Data, to file: URL) throws -> URL {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: file)
        return file
    }
}
