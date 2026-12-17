import Foundation
import Testing
@testable import ModernPlatforms

@Test
func edenFindsConfiguredNANDAndSplitRegisteredContent() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "EdenSystemProfileTest-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let home = root.appending(path: "Home", directoryHint: .isDirectory)
    let bundle = root.appending(path: "Apps/eden.app", directoryHint: .isDirectory)
    let data = root.appending(path: "XDG Data", directoryHint: .isDirectory)
    let config = root.appending(path: "XDG Config/eden", directoryHint: .isDirectory)
    let nand = root.appending(path: "External NAND", directoryHint: .isDirectory)
    let alias = bundle.deletingLastPathComponent().appending(path: "NAND Link", directoryHint: .isDirectory)
    for folder in [bundle, config, nand] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
    try files.createSymbolicLink(at: alias, withDestinationURL: nand)
    let configFile = config.appending(path: "qt-config.ini")
    try "[Data%20Storage]\nnand_directory=\"NAND Link\"\n".write(to: configFile, atomically: true, encoding: .utf8)
    let environment = ["XDG_DATA_HOME": data.path, "XDG_CONFIG_HOME": config.deletingLastPathComponent().path]

    let profile = try #require(SwitchSystemProfile(engine: .eden, application: bundle, environment: environment, home: home))
    #expect(profile.directory.path == data.appending(path: "eden").path)
    #expect(profile.firmware.path == alias.appending(path: "system/Contents/registered").path)
    #expect(profile.keyFinding == .missing)
    #expect(profile.firmwareFinding == .missing)

    try files.createDirectory(at: profile.firmware, withIntermediateDirectories: true)
    let ncaName = "0123456789abcdef0123456789abcdef.nca"
    let ignoredShard = profile.firmware.appending(path: "unexpected/\(ncaName)", directoryHint: .isDirectory)
    let knownShard = profile.firmware.appending(path: "000000ab/\(ncaName)", directoryHint: .isDirectory)
    for folder in [ignoredShard, knownShard] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
    try Data([1]).write(to: ignoredShard.appending(path: "00"))
    try Data().write(to: knownShard.appending(path: "00"))
    #expect(profile.firmwareFinding == .empty)
    try Data([1]).write(to: knownShard.appending(path: "00"))
    #expect(profile.firmwareFinding == .found)

    try "[Data Storage]\nnand_directory=missing\n".write(to: configFile, atomically: true, encoding: .utf8)
    let fallback = try #require(SwitchSystemProfile(engine: .eden, application: bundle, environment: environment, home: home))
    #expect(fallback.firmware.path == data.appending(path: "eden/nand/system/Contents/registered").path)

    let portable = bundle.deletingLastPathComponent().appending(path: "user", directoryHint: .isDirectory)
    try files.createDirectory(at: portable, withIntermediateDirectories: true)
    let portableProfile = try #require(SwitchSystemProfile(engine: .eden, application: bundle, environment: environment, home: home))
    #expect(portableProfile.directory.path == portable.path)
    #expect(portableProfile.keys.path == portable.appending(path: "keys/prod.keys").path)
    #expect(portableProfile.firmware.path == portable.appending(path: "nand/system/Contents/registered").path)
}

@Test
func ryubingUsesFallbackKeysOnlyInTheDefaultProfile() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "RyubingSystemProfileTest-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let home = root.appending(path: "Home", directoryHint: .isDirectory)
    let bundle = root.appending(path: "Apps/Ryujinx.app", directoryHint: .isDirectory)
    let standard = home.appending(path: "Library/Application Support/Ryujinx", directoryHint: .isDirectory)
    let primary = standard.appending(path: "system/prod.keys")
    let fallback = home.appending(path: ".switch/prod.keys")
    let xdg = root.appending(path: "XDG", directoryHint: .isDirectory)
    for folder in [bundle, primary.deletingLastPathComponent(), fallback.deletingLastPathComponent(), xdg] {
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try Data([1]).write(to: fallback)

    let user = try #require(SwitchSystemProfile(
        engine: .ryubing, application: bundle, environment: ["XDG_CONFIG_HOME": xdg.path, "XDG_DATA_HOME": xdg.path], home: home
    ))
    #expect(user.directory.path == standard.path)
    #expect(user.keys.path == fallback.path)
    #expect(user.keyFinding == .found)
    #expect(user.firmwareFinding == .missing)

    try Data().write(to: primary)
    let emptyPrimary = try #require(SwitchSystemProfile(engine: .ryubing, application: bundle, environment: [:], home: home))
    #expect(emptyPrimary.keys.path == primary.path)
    #expect(emptyPrimary.keyFinding == .empty)
    try files.removeItem(at: primary)
    try files.createDirectory(at: primary, withIntermediateDirectories: true)
    let directoryPrimary = try #require(SwitchSystemProfile(engine: .ryubing, application: bundle, environment: [:], home: home))
    #expect(directoryPrimary.keys.path == fallback.path)
    #expect(directoryPrimary.keyFinding == .found)
    try files.removeItem(at: primary)

    let siblingPortable = bundle.deletingLastPathComponent().appending(path: "portable", directoryHint: .isDirectory)
    try files.createDirectory(at: siblingPortable, withIntermediateDirectories: true)
    let standardArgument = ["HANDHELD_STUDIO_RYUBING_PROFILE": standard.path]
    let portable = try #require(SwitchSystemProfile(engine: .ryubing, application: bundle, environment: standardArgument, home: home))
    #expect(portable.directory.path == siblingPortable.path)
    #expect(portable.keys.path == siblingPortable.appending(path: "system/prod.keys").path)
    #expect(portable.keyFinding == .missing)

    let internalPortable = bundle.appending(path: "Contents/MacOS/portable", directoryHint: .isDirectory)
    try files.createDirectory(at: internalPortable, withIntermediateDirectories: true)
    let internalProfile = try #require(SwitchSystemProfile(engine: .ryubing, application: bundle, environment: [:], home: home))
    #expect(internalProfile.directory.path == internalPortable.path)

    // Upstream compares the custom argument lexically before considering portable mode.
    let alias = root.appending(path: "AliasOfStandard", directoryHint: .isDirectory)
    try files.createSymbolicLink(at: alias, withDestinationURL: standard)
    let customArgument = ["HANDHELD_STUDIO_RYUBING_PROFILE": alias.path]
    let custom = try #require(SwitchSystemProfile(engine: .ryubing, application: bundle, environment: customArgument, home: home))
    #expect(custom.directory.path == alias.path)
    #expect(custom.keys.path == alias.appending(path: "system/prod.keys").path)
    #expect(custom.keyFinding == .missing)
    #expect(custom.firmwareFinding == .missing)
}

@Test
func ryubingFindsLooseAndRegisteredFirmwareContent() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "RyubingFirmwareTest-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let home = root.appending(path: "Home", directoryHint: .isDirectory)
    try files.createDirectory(at: home.appending(path: "Library/Application Support"), withIntermediateDirectories: true)
    let bundle = root.appending(path: "Apps/Ryujinx.app", directoryHint: .isDirectory)
    let profile = try #require(SwitchSystemProfile(engine: .ryubing, application: bundle, environment: [:], home: home))
    let contents = profile.firmware.deletingLastPathComponent()
    let registeredNCA = profile.firmware.appending(path: "0123456789abcdef0123456789abcdef.nca", directoryHint: .isDirectory)
    let ignoredDirectory = contents.appending(path: "loose-directory.nca", directoryHint: .isDirectory)
    for folder in [registeredNCA, ignoredDirectory] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
    let data = Data([1])
    try data.write(to: profile.firmware.appending(path: "ignored-loose.nca"))
    try data.write(to: ignoredDirectory.appending(path: "00"))
    try data.write(to: contents.appending(path: "ignored-uppercase.NCA"))
    #expect(profile.firmwareFinding == .empty)

    let looseNCA = contents.appending(path: "loose.nca")
    try data.write(to: looseNCA)
    #expect(profile.firmwareFinding == .found)
    try files.removeItem(at: looseNCA)

    let splitNCA = registeredNCA.appending(path: "00")
    try Data().write(to: splitNCA)
    #expect(profile.firmwareFinding == .empty)
    try data.write(to: splitNCA)
    #expect(profile.firmwareFinding == .found)
    try files.removeItem(at: splitNCA)

    let registeredFolder = profile.firmware.appending(path: "legacy-folder", directoryHint: .isDirectory)
    try files.createDirectory(at: registeredFolder, withIntermediateDirectories: true)
    try data.write(to: registeredFolder.appending(path: "first-fragment"))
    #expect(profile.firmwareFinding == .found)
}
