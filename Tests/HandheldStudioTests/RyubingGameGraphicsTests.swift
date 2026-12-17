import Foundation
import ROMCatalog
import Testing
@testable import ModernPlatforms

@Test
func ryubingGameGraphicsStagesOnlyTheSelectedTitleAndKeepsLiveStorage() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "Ryubing Graphics \(UUID())", directoryHint: .isDirectory)
    let native = root.appending(path: "profile", directoryHint: .isDirectory)
    let app = root.appending(path: "Ryujinx.app", directoryHint: .isDirectory)
    try files.createDirectory(at: native, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }

    let mainConfig = native.appending(path: "Config.json")
    let selected = native.appending(path: "games/010000000AABA000", directoryHint: .isDirectory)
    let other = native.appending(path: "games/010000000AAC2000", directoryHint: .isDirectory)
    let selectedConfig = selected.appending(path: "Config.json")
    let otherConfig = other.appending(path: "Config.json")
    let update = selected.appending(path: "updates.json")
    let save = native.appending(path: "bis/user/save/Original.dat")
    let keys = native.appending(path: "system/prod.keys")
    let game = root.appending(path: "program.nca")
    for url in [selected, other, save.deletingLastPathComponent(), keys.deletingLastPathComponent()] {
        try files.createDirectory(at: url, withIntermediateDirectories: true)
    }
    let originalMain = Data(#"{"version":70,"res_scale":1,"backend_threading":"Auto","custom":{"keep":true}}"#.utf8)
    let originalSelected = Data(#"{"version":70,"res_scale":2,"backend_threading":"Off","audio_volume":0.3}"#.utf8)
    let originalOther = Data(#"{"version":70,"res_scale":4,"backend_threading":"On"}"#.utf8)
    try originalMain.write(to: mainConfig)
    try originalSelected.write(to: selectedConfig)
    try originalOther.write(to: otherConfig)
    try Data([1]).write(to: update)
    try Data([2]).write(to: save)
    try syntheticNCAKeys.write(to: keys)
    try syntheticNCA(program: true).write(to: game)

    let profile = try #require(SwitchSystemProfile(engine: .ryubing, application: app,
                                                   environment: ["HANDHELD_STUDIO_RYUBING_PROFILE": native.path], home: root))
    let staged = try RyubingGameGraphics.stage(.triple, for: game, application: app,
                                               profile: profile, titleID: "010000000aac2000", home: root, temporaryDirectory: root)
    let stagedMain = try graphicsDocument(staged.appending(path: "Config.json"))
    let stagedGame = try graphicsDocument(staged.appending(path: "games/010000000AABA000/Config.json"))
    #expect(stagedMain["res_scale"] as? Int == 3)
    #expect(stagedMain["backend_threading"] as? String == "Off")
    #expect((stagedMain["custom"] as? [String: Bool])?["keep"] == true)
    #expect(stagedGame["res_scale"] as? Int == 3)
    #expect(stagedGame["audio_volume"] as? Double == 0.3)
    #expect(try Data(contentsOf: staged.appending(path: "games/010000000AAC2000/Config.json")) == originalOther)
    #expect(staged.appending(path: "games/010000000AABA000/updates.json").resolvingSymlinksInPath().path ==
            update.resolvingSymlinksInPath().path)
    try Data([3]).write(to: staged.appending(path: "bis/user/save/New.dat"), options: .atomic)
    try Data([4]).write(to: staged.appending(path: "screenshots/First.png"), options: .atomic)
    try files.removeItem(at: staged)
    #expect(try Data(contentsOf: mainConfig) == originalMain)
    #expect(try Data(contentsOf: selectedConfig) == originalSelected)
    #expect(try Data(contentsOf: otherConfig) == originalOther)
    #expect(try Data(contentsOf: save.deletingLastPathComponent().appending(path: "New.dat")) == Data([3]))
    #expect(try Data(contentsOf: native.appending(path: "screenshots/First.png")) == Data([4]))
}

@Test
func switchBaseTitleIDReadsOnlyProgramNCAHeaders() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "Switch NCA header \(UUID())", directoryHint: .isDirectory)
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }
    let keys = root.appending(path: "prod.keys")
    let archive = root.appending(path: "direct.nca")
    try syntheticNCAKeys.write(to: keys)
    try syntheticNCA(program: true).write(to: archive)
    #expect(try SwitchDLCArchive.baseTitleID(archive, keys: keys) == "010000000AABA000")
    try syntheticNCA(program: false).write(to: archive)
    #expect(try SwitchDLCArchive.baseTitleID(archive, keys: keys) == nil)
    try Data(syntheticNCA(program: true).prefix(0xBFF)).write(to: archive)
    #expect(throws: SwitchDLCArchive.Issue.self) { try SwitchDLCArchive.baseTitleID(archive, keys: keys) }
}

private let syntheticNCAKeys = Data(("header_key = " + String(repeating: "00", count: 32)).utf8)

private func syntheticNCA(program: Bool) -> Data {
    // Two AES-XTS blocks for an original synthetic NCA3 header, with all-zero fixture keys.
    let first: [UInt8] = program
        ? [0xd5, 0x18, 0xdd, 0x4e, 0xca, 0xd6, 0xcf, 0x21, 0x44, 0x92, 0x9e, 0x38, 0x28, 0x66, 0x03, 0xab]
        : [0xe9, 0x18, 0xe8, 0x79, 0xde, 0x7a, 0xce, 0xa2, 0x89, 0x90, 0x8d, 0xb3, 0x57, 0x54, 0x3f, 0xa2]
    let second: [UInt8] = [0x23, 0x76, 0xbd, 0x84, 0x05, 0x3c, 0x2e, 0xf2, 0xd5, 0x2a, 0x85, 0x4f, 0x4f, 0x14, 0x8e, 0x6e]
    var archive = Data(repeating: 0, count: 0xC00)
    archive.replaceSubrange(0x200..<0x220, with: first + second)
    return archive
}

@Test
func ryubingGameGraphicsKeepsFallbackKeysAndStagesUnknownTitleOverrides() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "Ryubing Fallback \(UUID())", directoryHint: .isDirectory)
    let native = root.appending(path: "Library/Application Support/Ryujinx", directoryHint: .isDirectory)
    let custom = native.appending(path: "games/010000000AABB000", directoryHint: .isDirectory)
    let system = native.appending(path: "system", directoryHint: .isDirectory)
    let fallback = root.appending(path: ".switch", directoryHint: .isDirectory)
    let app = root.appending(path: "Ryujinx.app", directoryHint: .isDirectory)
    for item in [custom, system, fallback] { try files.createDirectory(at: item, withIntermediateDirectories: true) }
    defer { try? files.removeItem(at: root) }

    try Data(#"{"version":70,"res_scale":1}"#.utf8).write(to: native.appending(path: "Config.json"))
    try Data(#"{"version":70,"res_scale":4}"#.utf8).write(to: custom.appending(path: "Config.json"))
    try Data().write(to: system.appending(path: "Profiles.json"))
    try Data([4]).write(to: fallback.appending(path: "prod.keys"))
    try Data([5]).write(to: fallback.appending(path: "title.keys"))
    let profile = try #require(SwitchSystemProfile(engine: .ryubing, application: app,
                                                   environment: [:], home: root))
    let launch = try RyubingGameGraphics.stage(.double, for: root.appending(path: "unknown.nca"), application: app,
                                               profile: profile, home: root, temporaryDirectory: root)
    #expect(try graphicsDocument(launch.appending(path: "games/010000000AABB000/Config.json"))["res_scale"] as? Int == 2)
    #expect(try Data(contentsOf: launch.appending(path: "system/prod.keys")) == Data([4]))
    #expect(try Data(contentsOf: launch.appending(path: "system/title.keys")) == Data([5]))
    #expect(launch.appending(path: "system/Profiles.json").resolvingSymlinksInPath().path ==
            system.appending(path: "Profiles.json").resolvingSymlinksInPath().path)
    #expect(!files.fileExists(atPath: system.appending(path: "prod.keys").path))

    let config = custom.appending(path: "Config.json")
    try Data(#"{"version":70,"res_scale":1,"backend_threading":"Off"}"#.utf8).write(to: config)
    #expect(throws: RyubingGameGraphics.Issue.unresolvedThreadingConfiguration) {
        try RyubingGameGraphics.stage(.double, for: root.appending(path: "unknown.nca"), application: app,
                                      profile: profile, home: root, temporaryDirectory: root)
    }
}

@Test(arguments: ["user", "portable", "custom alias"])
func ryubingGraphicsKeepsTheOriginalKeyLocationsForEachLaunchMode(_ mode: String) throws {
    let files = FileManager.default
    let home = files.temporaryDirectory.appending(path: "Ryubing Key Layout \(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: home) }
    let app = home.appending(path: "Ryujinx.app", directoryHint: .isDirectory)
    let user = home.appending(path: "Library/Application Support/Ryujinx", directoryHint: .isDirectory)
    let native = mode == "portable" ? home.appending(path: "portable", directoryHint: .isDirectory) : user
    let system = native.appending(path: "system", directoryHint: .isDirectory)
    let fallback = home.appending(path: ".switch", directoryHint: .isDirectory)
    for folder in [system, fallback] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
    let config = native.appending(path: "Config.json")
    let originalConfig = Data(#"{"version":70,"res_scale":1}"#.utf8)
    try originalConfig.write(to: config)

    try Data([1]).write(to: system.appending(path: "prod.keys"))
    try Data().write(to: system.appending(path: "console.keys"))
    for (index, name) in SwitchSystemProfile.ryubingKeyNames.enumerated() {
        try Data([UInt8(10 + index)]).write(to: fallback.appending(path: name))
    }
    let alias = home.appending(path: "Custom")
    var environment: [String: String] = [:]
    if mode == "custom alias" {
        try files.createSymbolicLink(at: alias, withDestinationURL: user)
        environment["HANDHELD_STUDIO_RYUBING_PROFILE"] = alias.path
    }

    let profile = try #require(SwitchSystemProfile(engine: .ryubing, application: app, environment: environment, home: home))
    let staged = try RyubingGameGraphics.stage(.triple, for: home.appending(path: "Game.nsp"),
                                               application: app, profile: profile, home: home, temporaryDirectory: home)
    let launchSystem = staged.appending(path: "system", directoryHint: .isDirectory)
    #expect(try Data(contentsOf: launchSystem.appending(path: "prod.keys")) == Data([1]))
    #expect(try Data(contentsOf: launchSystem.appending(path: "console.keys")).isEmpty)
    if mode == "user" {
        #expect(try Data(contentsOf: launchSystem.appending(path: "title.keys")) == Data([11]))
        #expect(try Data(contentsOf: launchSystem.appending(path: "dev.keys")) == Data([13]))
    } else {
        #expect(launchSystem.resolvingSymlinksInPath().path == system.resolvingSymlinksInPath().path)
        #expect(!files.fileExists(atPath: launchSystem.appending(path: "title.keys").path))
        #expect(!files.fileExists(atPath: launchSystem.appending(path: "dev.keys").path))
    }
    let account = Data(#"{"Profiles":[]}"#.utf8)
    try account.write(to: launchSystem.appending(path: "Profiles.json"))
    try files.removeItem(at: staged)
    #expect(try Data(contentsOf: profile.accountProfiles) == account)
    #expect(try Data(contentsOf: config) == originalConfig)
    #expect(!files.fileExists(atPath: system.appending(path: "title.keys").path))
    #expect(!files.fileExists(atPath: system.appending(path: "dev.keys").path))
}

private func graphicsDocument(_ file: URL) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
}
