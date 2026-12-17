import Foundation
import Testing
@testable import ModernPlatforms

@Test
func edenWirelessContentKeepsNativeProfilesAndRestoresNonLaunchSettings() throws {
    let fixture = try WirelessEdenProfileFixture()
    defer { fixture.remove() }
    let source = fixture.settings(0)
    let previous = #"""
    [UI]
    Paths\external_content_dirs\size=1
    Paths\external_content_dirs\1\path=/ordinary/updates
    theme=dark
    [DisabledAddOns]
    size=0
    """#
    try previous.write(to: source, atomically: true, encoding: .utf8)
    let update = fixture.root.appending(path: "Selected Hero Patch.nsp")
    try makeWirelessTestArchive(at: update)
    let content = EdenWirelessContent(
        first: .init(update: .init(titleID: 0x0100_0000_0000_1000, package: update)),
        second: nil
    )
    let session = try content.prepare(games: fixture.games, environments: fixture.environments, application: fixture.application)
    defer { session.discard() }
    let overlay = try fixture.overlaySettings(of: session, player: 0)
    let seeded = try String(contentsOf: overlay, encoding: .utf8)
    #expect(seeded.contains("Update (SDMC)"))
    #expect(!seeded.contains("/ordinary/updates"))
    #expect(session.labels == ["Selected Hero Patch.nsp", nil])
    #expect(session.environments[0]["XDG_DATA_HOME"] == fixture.environments[0]["XDG_DATA_HOME"])
    #expect(session.environments[1] == fixture.environments[1])
    #expect(try String(contentsOf: source, encoding: .utf8) == previous)

    try (seeded.replacingOccurrences(of: "theme=dark", with: "theme=light") + "\n[Multiplayer]\nnickname=Moon\n")
        .write(to: overlay, atomically: true, encoding: .utf8)
    let input = overlay.deletingLastPathComponent().appending(path: "input/Moon.ini")
    try FileManager.default.createDirectory(at: input.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "[Controller]\nname=Moon\n".write(to: input, atomically: true, encoding: .utf8)

    session.finish(startedPlayers: [0])
    let persisted = try String(contentsOf: source, encoding: .utf8)
    #expect(persisted.contains("theme=light"))
    #expect(persisted.contains("nickname=Moon"))
    #expect(persisted.contains(#"Paths\external_content_dirs\1\path=/ordinary/updates"#))
    #expect(!persisted.contains("Update (SDMC)"))
    #expect(!persisted.contains("HandheldEdenUpdate-"))
    #expect(try String(contentsOf: source.deletingLastPathComponent().appending(path: "input/Moon.ini"), encoding: .utf8)
        == "[Controller]\nname=Moon\n")
    #expect(!FileManager.default.fileExists(atPath: overlay.path))
}

@Test(arguments: [false, true])
func edenWirelessContentRejectsSharedStorageAndPortablePrecedence(useUpdate: Bool) throws {
    let fixture = try WirelessEdenProfileFixture()
    defer { fixture.remove() }
    let selection: EdenWirelessContent.Selection? = useUpdate
        ? .init(update: .init(titleID: 0x0100_0000_0000_1000, package: nil))
        : nil
    let content = EdenWirelessContent(first: selection, second: nil)
    let otherPlayerData = try #require(fixture.environments[0]["XDG_DATA_HOME"])
    let secondPlayerSettings = fixture.settings(1)
    try "[Data%20Storage]\nsave_directory=\"\(otherPlayerData)\"\n".write(
        to: secondPlayerSettings, atomically: true, encoding: .utf8
    )
    #expect(throws: (any Error).self) {
        try content.prepare(games: fixture.games, environments: fixture.environments, application: fixture.application)
    }
    try "".write(to: secondPlayerSettings, atomically: true, encoding: .utf8)
    let portable = URL(fileURLWithPath: otherPlayerData, isDirectory: true).appending(path: "user")
    try FileManager.default.createDirectory(at: portable, withIntermediateDirectories: false)
    #expect(throws: (any Error).self) {
        try content.prepare(games: fixture.games, environments: fixture.environments, application: fixture.application)
    }
    try FileManager.default.removeItem(at: portable)
    let data = URL(fileURLWithPath: otherPlayerData, isDirectory: true)
    let saves = data.appending(path: "eden/nand")
    try FileManager.default.createDirectory(at: saves.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: saves, withDestinationURL: fixture.root)
    #expect(throws: (any Error).self) {
        try content.prepare(games: fixture.games, environments: fixture.environments, application: fixture.application)
    }
}

@Test
func edenWirelessContentDoesNotReplaceNewerNativeSettings() throws {
    let fixture = try WirelessEdenProfileFixture()
    defer { fixture.remove() }
    let source = fixture.settings(0)
    try "[UI]\ntheme=dark\n".write(to: source, atomically: true, encoding: .utf8)
    let content = EdenWirelessContent(first: .init(update: .init(titleID: 0x0100_0000_0000_1000, package: nil)), second: nil)
    let session = try content.prepare(games: fixture.games, environments: fixture.environments, application: fixture.application)
    defer { session.discard() }
    let overlay = try fixture.overlaySettings(of: session, player: 0)
    let seeded = try String(contentsOf: overlay, encoding: .utf8)
    try seeded.replacingOccurrences(of: "theme=dark", with: "theme=light")
        .write(to: overlay, atomically: true, encoding: .utf8)
    let externalEdit = "[UI]\ntheme=blue\n"
    try externalEdit.write(to: source, atomically: true, encoding: .utf8)
    session.finish(startedPlayers: [0])
    #expect(try String(contentsOf: source, encoding: .utf8) == externalEdit)
}

@Test
func edenWirelessDLCChecksTheSelectedPlayersKeys() throws {
    let fixture = try WirelessEdenProfileFixture()
    defer { fixture.remove() }
    let firstPlayerData = try #require(fixture.environments[0]["XDG_DATA_HOME"])
    let firstKeys = URL(fileURLWithPath: firstPlayerData, isDirectory: true).appending(path: "eden/keys/prod.keys")
    try FileManager.default.createDirectory(at: firstKeys.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "header_key = \(String(repeating: "0", count: 64))".write(to: firstKeys, atomically: true, encoding: .utf8)
    let dlc = EdenGameDLC(titleID: 0x0100_0000_0000_1000,
                         mode: .additionalPackages([fixture.root.appending(path: "Extra.nsp")]))
    let content = EdenWirelessContent(first: nil, second: .init(dlc: dlc))
    do {
        let session = try content.prepare(games: fixture.games, environments: fixture.environments, application: fixture.application)
        session.discard()
        Issue.record("The second player unexpectedly inherited another profile's keys")
    } catch {
        #expect(error.localizedDescription.contains("玩家 2 缺少可读取的 Switch 密钥"))
    }
}

private struct WirelessEdenProfileFixture {
    let root: URL
    let environments: [[String: String]]
    var application: URL { root.appending(path: "Engines/Eden Local.app") }
    var games: [URL] { [root.appending(path: "Game A.nsp"), root.appending(path: "Game B.nsp")] }

    init() throws {
        let testRoot = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "EdenWirelessTests-\(UUID())", directoryHint: .isDirectory)
        root = testRoot
        environments = try [1, 2].map { number in
            let profile = testRoot.appending(path: "Player \(number)", directoryHint: .isDirectory)
            let config = profile.appending(path: "config", directoryHint: .isDirectory)
            let data = profile.appending(path: "data", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: config.appending(path: "eden"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            return ["XDG_CONFIG_HOME": config.path, "XDG_DATA_HOME": data.path]
        }
    }

    func settings(_ player: Int) -> URL {
        URL(fileURLWithPath: environments[player]["XDG_CONFIG_HOME"]!, isDirectory: true).appending(path: "eden/qt-config.ini")
    }

    func overlaySettings(of session: EdenWirelessContentSession, player: Int) throws -> URL {
        let location = try #require(session.environments[player]["XDG_CONFIG_HOME"])
        return URL(fileURLWithPath: location, isDirectory: true).appending(path: "eden/qt-config.ini")
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private func makeWirelessTestArchive(at file: URL) throws {
    var bytes = Data("PFS0".utf8)
    func append(_ value: UInt64, width: Int) {
        for shift in 0..<width { bytes.append(UInt8(truncatingIfNeeded: value >> (shift * 8))) }
    }
    let name = Data("content.nca\0".utf8)
    append(1, width: 4)
    append(UInt64(name.count), width: 4)
    append(0, width: 4)
    append(0, width: 8)
    append(0xC00, width: 8)
    append(0, width: 4)
    append(0, width: 4)
    bytes.append(name)
    bytes.append(Data(repeating: 0, count: 0xC00))
    try bytes.write(to: file)
}
