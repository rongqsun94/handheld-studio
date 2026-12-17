import Foundation
import Testing
@testable import ModernPlatforms

@Test
func ryubingWirelessProfilesCopySystemAssetsAndKeepEachPlayersSavesSeparate() throws {
    let fixture = try RyubingWirelessFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let productionKey = try fixture.write("home/.switch/prod.keys", bytes: "fixture key")
    try fixture.write("home/.switch/title.keys", bytes: "fixture title")
    let firmwareID = "01111111111111111111111111111111.nca"
    let segmented = "bis/system/Contents/registered/\(firmwareID)/00"
    try fixture.write("\(fixture.solo)/\(segmented)", bytes: "registered content")
    let looseID = "02222222222222222222222222222222.nca"
    try fixture.write("\(fixture.solo)/bis/system/Contents/\(looseID)", bytes: "loose content")
    try fixture.write("\(fixture.solo)/bis/user/save/Game.sav", bytes: "original")
    let originalSettings = #"{"version":70,"res_scale":3,"multiplayer_mode":2,"show_confirm_exit":true}"#
    let soloConfig = try fixture.write("\(fixture.solo)/Config.json", bytes: originalSettings)

    let players = try fixture.prepare()
    #expect(players.count == 2)
    #expect(players[0] != players[1])
    for player in players {
        let config = try readWirelessConfig(player.appending(path: "Config.json"))
        #expect(config["res_scale"] as? Int == 3)
        #expect(config["multiplayer_mode"] as? Int == 1)
        #expect(config["ldn_server"] as? String == "127.0.0.1")
        #expect(config["multiplayer_ldn_passphrase"] as? String == "pair-private")
        #expect(config["multiplayer_disable_p2p"] as? Bool == true)
        #expect(config["enable_internet_access"] as? Bool == false)
        #expect(config["show_confirm_exit"] as? Bool == true)
        #expect(try Data(contentsOf: player.appending(path: "system/prod.keys")) == Data("fixture key".utf8))
        #expect(try Data(contentsOf: player.appending(path: "system/title.keys")) == Data("fixture title".utf8))
        #expect(try Data(contentsOf: player.appending(path: segmented)) == Data("registered content".utf8))
        #expect(try Data(contentsOf: player.appending(path: "bis/system/Contents/registered/\(looseID)/00"))
                == Data("loose content".utf8))
        #expect(!FileManager.default.fileExists(atPath: player.appending(path: "bis/user/save/Game.sav").path))
    }
    let save = try fixture.write("Pair/Player 1/bis/user/save/Game.sav", bytes: "local")
    try Data("player one key".utf8).write(to: players[0].appending(path: "system/prod.keys"))
    _ = try fixture.prepare(passphrase: "replacement")
    #expect(try String(contentsOf: save, encoding: .utf8) == "local")
    #expect(try String(contentsOf: productionKey, encoding: .utf8) == "fixture key")
    #expect(try String(contentsOf: players[1].appending(path: "system/prod.keys"), encoding: .utf8) == "fixture key")
    #expect(try String(contentsOf: soloConfig, encoding: .utf8) == originalSettings)
}

@Test
func ryubingWirelessProfilesOverrideLayeredNetworkSettingsWithoutChangingOtherPreferences() throws {
    let fixture = try RyubingWirelessFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.write("\(fixture.solo)/system/prod.keys", bytes: "main profile key")
    try fixture.write("home/.switch/title.keys", bytes: "home title key")
    let gamePath = "games/0100000012ab2000/Config.json"
    let configFile = try fixture.write("Pair/Player 1/\(gamePath)",
        bytes: #"{"version":70,"multiplayer_mode":2,"ldn_server":"example.invalid","audio_volume":0.25,"skip_user_profiles":true,"backend_threading":"Off","focus_lost_action_type":"Pause"}"#)
    let players = try fixture.prepare()
    let config = try readWirelessConfig(configFile)
    #expect(config["ldn_server"] as? String == "127.0.0.1")
    #expect(config["multiplayer_mode"] as? Int == 1)
    #expect(config["multiplayer_disable_p2p"] as? Bool == true)
    #expect(config["multiplayer_ldn_passphrase"] as? String == "pair-private")
    #expect(config["audio_volume"] as? Double == 0.25)
    #expect(config["skip_user_profiles"] as? Bool == true)
    #expect(config["backend_threading"] as? String == "Off")
    #expect(config["focus_lost_action_type"] as? String == "DoNothing")
    #expect(try Data(contentsOf: players[0].appending(path: "system/prod.keys")) == Data("main profile key".utf8))
    #expect(try Data(contentsOf: players[0].appending(path: "system/title.keys")) == Data("home title key".utf8))
    #expect(!FileManager.default.fileExists(atPath: players[1].appending(path: gamePath).path))
    let firstConfig = try readWirelessConfig(players[0].appending(path: "Config.json"))
    #expect(firstConfig["backend_threading"] as? String == "Off")
    let defaultConfig = try readWirelessConfig(players[1].appending(path: "Config.json"))
    #expect(defaultConfig["res_scale"] as? Int == 1)
    try fixture.write("Pair/Player 1/games/0100000012ab4000/Config.json",
                      bytes: #"{"version":70,"backend_threading":"On"}"#)
    #expect(throws: RyubingWirelessProfiles.Issue.unresolvedThreading) {
        try fixture.prepare(passphrase: "will-not-apply")
    }
    let unchanged = try readWirelessConfig(players[0].appending(path: "Config.json"))
    #expect(unchanged["multiplayer_ldn_passphrase"] as? String == "pair-private")
}

@Test
func ryubingWirelessProfilesRejectSharedWritableStorageAndBundleWideNetworkOverrides() throws {
    let fixture = try RyubingWirelessFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let outside = try fixture.write("solo/save/Game.sav", bytes: "keep")
    let player = fixture.root.appending(path: "Pair/Player 1", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: player, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: player.appending(path: "bis"),
                                              withDestinationURL: outside.deletingLastPathComponent())
    #expect(throws: RyubingWirelessProfiles.Issue.invalidProfiles) { try fixture.prepare() }
    #expect(try String(contentsOf: outside, encoding: .utf8) == "keep")
    try fixture.write("Ryujinx.app/Contents/MacOS/Config.json", bytes: #"{"version":70}"#)
    #expect(throws: RyubingWirelessProfiles.Issue.bundleConfiguration) { try fixture.prepare() }
}

private func readWirelessConfig(_ file: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: file)
    let values = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    return try #require(values)
}

private struct RyubingWirelessFixture {
    let root = FileManager.default.temporaryDirectory.appending(path: "RyubingWireless-\(UUID())")
    let solo = "home/Library/Application Support/Ryujinx"

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try write("defaults.json", bytes: #"{"version":70,"res_scale":1}"#)
        try write("\(solo)/.fixture", bytes: "")
    }

    func prepare(passphrase: String = "pair-private") throws -> [URL] {
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        return try RyubingWirelessProfiles.prepare(
            games: [root.appending(path: "first.xci"), root.appending(path: "second.nsp")],
            root: root.appending(path: "Pair", directoryHint: .isDirectory),
            application: root.appending(path: "Ryujinx.app"), passphrase: passphrase,
            environment: [:], home: home, defaults: root.appending(path: "defaults.json"))
    }

    @discardableResult
    func write(_ relative: String, bytes: String) throws -> URL {
        let file = root.appending(path: relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes.utf8).write(to: file)
        return file
    }
}
