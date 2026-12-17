import Foundation
import ROMCatalog
import Testing
@testable import ModernPlatforms

@Test
func edenSelectedUpdateReplacesTheExternalDirectoryAndPreservesOtherAddOns() throws {
    let external = URL(fileURLWithPath: "/tmp/Selected Eden Update", isDirectory: true)
    let result = try EdenUpdateINI.make(edenUpdateFixture, titleID: edenUpdateTitleID, update: .package(external))
    let ui = edenSection("UI", in: result)
    #expect(ui.filter { $0.hasPrefix(#"Paths\external_content_dirs\"#) } == [
        #"Paths\external_content_dirs\size=1"#,
        #"Paths\external_content_dirs\1\path=\#(external.path)"#
    ])
    #expect(ui.contains(#"Paths\gamedirs\1\path=/games"#))
    #expect(ui.contains("theme=dark"))
    #expect(edenSection("Data%20Storage", in: result) == edenSection("Data%20Storage", in: edenUpdateFixture))

    let addOns = edenSection("DisabledAddOns", in: result)
    #expect(addOns.filter { $0.hasPrefix("size=") } == ["size=2"])
    #expect(addOns.filter { $0.hasPrefix(#"1\"#) } == [
        #"1\title_id=\#(edenUpdateTitleID)"#,
        #"1\title_id\default=false"#,
        #"1\disabled\size=5"#,
        #"1\disabled\1\d="High Resolution""#,
        #"1\disabled\1\d\default=false"#,
        #"1\disabled\2\d=DLC"#,
        #"1\disabled\2\d\default=false"#,
        #"1\disabled\3\d=Update@Visuals"#,
        #"1\disabled\3\d\default=false"#,
        #"1\disabled\4\d=Update (NAND)"#,
        #"1\disabled\4\d\default=false"#,
        #"1\disabled\5\d=Update (SDMC)"#,
        #"1\disabled\5\d\default=false"#
    ])
    #expect(addOns.filter { $0.hasPrefix(#"2\"#) } ==
        edenSection("DisabledAddOns", in: edenUpdateFixture).filter { $0.hasPrefix(#"2\"#) })
}

@Test
func edenBaseLaunchKeepsExternalDirectoriesAndDisablesEachUpdateSource() throws {
    let titleID: UInt64 = 0x0100_0000_0000_3000
    let result = try EdenUpdateINI.make(edenUpdateFixture, titleID: titleID, update: .base)
    #expect(edenSection("UI", in: result) == edenSection("UI", in: edenUpdateFixture))

    let addOns = edenSection("DisabledAddOns", in: result)
    #expect(addOns.filter { $0.hasPrefix("size=") } == ["size=3"])
    #expect(addOns.filter { $0.hasPrefix(#"3\"#) } == [
        #"3\title_id=\#(titleID)"#,
        #"3\title_id\default=false"#,
        #"3\disabled\size=3"#,
        #"3\disabled\1\d=Update"#,
        #"3\disabled\1\d\default=false"#,
        #"3\disabled\2\d=Update (NAND)"#,
        #"3\disabled\2\d\default=false"#,
        #"3\disabled\3\d=Update (SDMC)"#,
        #"3\disabled\3\d\default=false"#
    ])
    #expect(addOns.filter { $0.hasPrefix(#"1\"#) || $0.hasPrefix(#"2\"#) } ==
        edenSection("DisabledAddOns", in: edenUpdateFixture).filter { !$0.hasPrefix("size=") })
}

@Test
func edenUpdateSessionKeepsTheConfiguredProfileUnchanged() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "EdenUpdateProfileTest-\(UUID())", directoryHint: .isDirectory)
    let config = root.appending(path: "UserConfig", directoryHint: .isDirectory)
    let original = config.appending(path: "eden", directoryHint: .isDirectory)
    let application = root.appending(path: "Apps/eden.app", directoryHint: .isDirectory)
    let profiles = ["custom/0100000000001000.ini", "input/controller.ini"]
    defer { try? files.removeItem(at: root) }
    try files.createDirectory(at: application, withIntermediateDirectories: true)
    for path in profiles {
        let file = original.appending(path: path)
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "[Profile]\nname=\(path)\n".write(to: file, atomically: true, encoding: .utf8)
    }
    let nativeINI = original.appending(path: "qt-config.ini")
    try edenUpdateFixture.write(to: nativeINI, atomically: true, encoding: .utf8)

    let session = try EdenUpdateSession.create(
        for: EdenGameUpdate(titleID: edenUpdateTitleID | 0x800, package: nil),
        game: root.appending(path: "Game.nsp"), application: application,
        environment: ["XDG_CONFIG_HOME": config.path]
    )
    defer { try? files.removeItem(at: session.directory) }
    let sessionConfig = session.configuration.appending(path: "eden", directoryHint: .isDirectory)
    let sessionINI = sessionConfig.appending(path: "qt-config.ini")
    let generated = try String(contentsOf: sessionINI, encoding: .utf8)
    #expect(generated == (try EdenUpdateINI.make(edenUpdateFixture, titleID: edenUpdateTitleID, update: .base)))
    #expect(try String(contentsOf: nativeINI, encoding: .utf8) == edenUpdateFixture)

    for path in ["qt-config.ini"] + profiles {
        let originalFile = original.appending(path: path)
        let sessionFile = sessionConfig.appending(path: path)
        let originalData = try Data(contentsOf: originalFile)
        if path != "qt-config.ini" {
            #expect(try Data(contentsOf: sessionFile) == originalData)
        }
        let handle = try FileHandle(forWritingTo: sessionFile)
        try handle.write(contentsOf: Data("Session changed".utf8))
        try handle.close()
        #expect(try Data(contentsOf: originalFile) == originalData)
    }
}

@Test
func edenUpdateLaunchChecksAReplacedPackageAndStillAllowsAnUnverifiedPackageWithoutKeys() throws {
    let fixture = try SwitchIdentificationFixture()
    defer { fixture.remove() }
    let game = try fixture.package([.baseProgram, .baseMeta])
    let update = try fixture.package([.baseProgram, .updateMeta])
    let keys = fixture.folder.appending(path: "Data/eden/keys/prod.keys")
    let configuration = fixture.folder.appending(path: "Config/eden/qt-config.ini")
    let application = fixture.folder.appending(path: "eden.app")
    try FileManager.default.createDirectory(at: keys.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: configuration.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: fixture.keys, to: keys)
    try edenUpdateFixture.write(to: configuration, atomically: true, encoding: .utf8)
    let environment = ["XDG_DATA_HOME": fixture.folder.appending(path: "Data").path,
                       "XDG_CONFIG_HOME": fixture.folder.appending(path: "Config").path]
    let selection = EdenGameUpdate(titleID: 0x0100000012AB2800, package: update)
    let accepted = try EdenUpdateSession.create(for: selection, game: game, application: application, environment: environment)
    defer { try? FileManager.default.removeItem(at: accepted.directory) }
    let wrongPackage = try fixture.package([.addOnData])
    try Data(contentsOf: wrongPackage).write(to: update, options: .atomic)
    #expect(throws: SwitchUpdateValidation.Issue.addOnOnly) {
        try EdenUpdateSession.create(for: selection, game: game, application: application, environment: environment)
    }
    let originalUpdate = try fixture.package([.updateMeta, .updateControl])
    try Data(contentsOf: originalUpdate).write(to: update, options: .atomic)
    try FileManager.default.removeItem(at: keys)
    let unverified = try EdenUpdateSession.create(for: selection, game: game, application: application, environment: environment)
    defer { try? FileManager.default.removeItem(at: unverified.directory) }
    #expect(try String(contentsOf: configuration, encoding: .utf8) == edenUpdateFixture)
}

@Test
func edenSelectedUpdateCarriesForwardOnlyNativeDLCForTheSameGame() throws {
    let fixture = try SwitchIdentificationFixture()
    defer { fixture.remove() }
    let files = FileManager.default
    let game = try fixture.package([.baseProgram, .baseMeta])
    let update = try fixture.package([.updateMeta, .updateProgram])
    let nativeDLC = try fixture.package([.addOnData])
    let incompleteMixed = try fixture.package([.addOnData, .updateMeta, .updateProgram])
    let explicitDLC = try fixture.package([.addOnData])
    let external = fixture.folder.appending(path: "Native 外部内容", directoryHint: .isDirectory)
    let nested = external.appending(path: "Add-ons")
    try files.createDirectory(at: nested, withIntermediateDirectories: true)
    try files.moveItem(at: incompleteMixed, to: external.appending(path: "Incomplete mixed.nsp"))
    let mixed = external.appending(path: "Newer mixed.nsp")
    let mixedBytes = SwitchIdentificationFixture.package([
        ("update.cnmt.nca", SwitchIdentificationFixture.Header.updateMeta.data),
        ("update.nca", SwitchIdentificationFixture.Header.updateProgram.data),
        ("orchard.cnmt.nca", SwitchIdentificationFixture.Header.addOnMeta.data),
        ("orchard.nca", SwitchIdentificationFixture.Header.addOnData.data),
    ])
    try mixedBytes.write(to: mixed)
    try files.copyItem(at: update, to: external.appending(path: "Update.nsp"))
    try files.copyItem(at: game, to: external.appending(path: "Other file.XCI"))
    let orchard = nested.appending(path: "Orchard.NSP")
    try files.moveItem(at: nativeDLC, to: orchard)
    try files.createSymbolicLink(at: nested.appending(path: "Back"), withDestinationURL: external)

    let keys = fixture.folder.appending(path: "Data/eden/keys/prod.keys")
    let configuration = fixture.folder.appending(path: "Config/eden/qt-config.ini")
    try files.createDirectory(at: keys.deletingLastPathComponent(), withIntermediateDirectories: true)
    try files.createDirectory(at: configuration.deletingLastPathComponent(), withIntermediateDirectories: true)
    try files.copyItem(at: fixture.keys, to: keys)
    let source = #"""
    [UI]
    Paths\external_content_dirs\size=0x1
    Paths\external_content_dirs\1\path="Native 外部内容"
    Paths\external_content_dirs\1\path\default=true
    """#
    try source.write(to: configuration, atomically: true, encoding: .utf8)
    #expect(EdenUpdateINI.externalDirectories(in: source, relativeTo: fixture.folder) == [external])
    let environment = ["XDG_DATA_HOME": fixture.folder.appending(path: "Data").path,
                       "XDG_CONFIG_HOME": fixture.folder.appending(path: "Config").path]
    let application = fixture.folder.appending(path: "eden.app")
    let titleID: UInt64 = 0x0100000012AB2000
    let selected = EdenGameUpdate(titleID: titleID, package: update)
    let dlc = EdenGameDLC(titleID: titleID, mode: .additionalPackages([explicitDLC]))
    let session = try EdenUpdateSession.create(for: selected, dlc: dlc, game: game, application: application,
                                               environment: environment, workingDirectory: fixture.folder)
    defer { try? files.removeItem(at: session.directory) }
    let configured = try String(contentsOf: session.configuration.appending(path: "eden/qt-config.ini"), encoding: .utf8)
    let retained = session.directory.appending(path: "External DLC", directoryHint: .isDirectory)
    #expect(EdenUpdateINI.externalDirectories(in: configured, relativeTo: fixture.folder) == [
        retained,
        session.directory.appending(path: "Update", directoryHint: .isDirectory),
        session.directory.appending(path: "DLC-1", directoryHint: .isDirectory),
    ])
    #expect(try files.contentsOfDirectory(atPath: retained.path).sorted() == ["00000000.nsp", "00000001.nsp"])
    let filtered = retained.appending(path: "00000000.nsp")
    let content = try SwitchDLCArchive.inspect(filtered, keys: keys, titleID: titleID, requireDLCOnly: true)
    #expect(content.map(\.path) == ["/orchard.nca"])
    #expect(try Data(contentsOf: mixed) == mixedBytes)
    #expect(retained.appending(path: "00000001.nsp").resolvingSymlinksInPath().path == orchard.resolvingSymlinksInPath().path)
    #expect(try String(contentsOf: configuration, encoding: .utf8) == source)

    let disabled = try EdenUpdateSession.create(for: selected, dlc: .init(titleID: titleID, mode: .disabled),
                                                game: game, application: application, environment: environment,
                                                workingDirectory: fixture.folder)
    defer { try? files.removeItem(at: disabled.directory) }
    #expect(!files.fileExists(atPath: disabled.directory.appending(path: "External DLC").path))
}

@Test
func edenDLCAppendsExternalDirectoriesWithoutChangingTheNativeUpdateChoice() throws {
    let firstDLC = URL(fileURLWithPath: "/tmp/Eden DLC 1", isDirectory: true)
    let secondDLC = URL(fileURLWithPath: "/tmp/Eden DLC 2", isDirectory: true)
    let result = try EdenUpdateINI.make(edenUpdateFixture, titleID: edenUpdateTitleID, update: nil,
                                       dlc: .directories([firstDLC, secondDLC]))
    let ui = edenSection("UI", in: result)
    #expect(ui.contains(#"Paths\external_content_dirs\size=4"#))
    #expect(ui.contains(#"Paths\external_content_dirs\1\path=/usual/updates"#))
    #expect(ui.contains(#"Paths\external_content_dirs\2\path=/usual/dlc"#))
    #expect(ui.contains(#"Paths\external_content_dirs\3\path=\#(firstDLC.path)"#))
    #expect(ui.contains(#"Paths\external_content_dirs\4\path=\#(secondDLC.path)"#))
    let addOns = edenSection("DisabledAddOns", in: result)
    #expect(addOns.filter { $0.hasPrefix(#"1\"#) && $0.contains(#"\d="#) } == [
        #"1\disabled\1\d=Update"#,
        #"1\disabled\2\d=Update@131072"#,
        #"1\disabled\3\d=Update (SDMC)"#,
        #"1\disabled\4\d="High Resolution""#,
        #"1\disabled\5\d=Update@Visuals"#
    ])
}

@Test
func edenUpdateAndDLCShareTheTemporaryConfiguration() throws {
    let external = URL(fileURLWithPath: "/tmp/staged Eden Update", isDirectory: true)
    let dlc = URL(fileURLWithPath: "/tmp/staged Eden DLC", isDirectory: true)
    let enabled = try EdenUpdateINI.make(edenUpdateFixture, titleID: edenUpdateTitleID, update: .package(external),
                                        dlc: .directories([dlc]))
    #expect(edenSection("UI", in: enabled).filter { $0.hasPrefix(#"Paths\external_content_dirs\"#) } == [
        #"Paths\external_content_dirs\size=2"#,
        #"Paths\external_content_dirs\1\path=\#(external.path)"#,
        #"Paths\external_content_dirs\2\path=\#(dlc.path)"#
    ])
    let disabled = try EdenUpdateINI.make(enabled, titleID: edenUpdateTitleID, update: nil, dlc: .disabled)
    #expect(edenSection("UI", in: disabled) == edenSection("UI", in: enabled))
    #expect(edenSection("DisabledAddOns", in: disabled).filter { $0.hasPrefix(#"1\"#) && $0.contains(#"\d="#) } == [
        #"1\disabled\1\d="High Resolution""#,
        #"1\disabled\2\d=Update@Visuals"#,
        #"1\disabled\3\d=Update (NAND)"#,
        #"1\disabled\4\d=Update (SDMC)"#,
        #"1\disabled\5\d=DLC"#
    ])
}

private let edenUpdateTitleID: UInt64 = 0x0100_0000_0000_2000

private let edenUpdateFixture = #"""
[UI]
theme=dark
Paths\gamedirs\1\path=/games
Paths\external_content_dirs\size=2
Paths\external_content_dirs\1\path=/usual/updates
Paths\external_content_dirs\2\path=/usual/dlc
[Data%20Storage]
nand_directory=/user/nand
[DisabledAddOns]
size=2
1\title_id=\#(edenUpdateTitleID)
1\title_id\default=false
1\disabled\size=7
1\disabled\1\d=Update
1\disabled\1\d\default=false
1\disabled\2\d=Update@131072
1\disabled\2\d\default=false
1\disabled\3\d=Update (SDMC)
1\disabled\3\d\default=false
1\disabled\4\d="High Resolution"
1\disabled\4\d\default=false
1\disabled\5\d=DLC
1\disabled\5\d\default=false
1\disabled\6\d=Update@Visuals
1\disabled\6\d\default=false
1\disabled\7\d=Ignored Default
1\disabled\7\d\default=true
2\title_id=72057594037936128
2\title_id\default=false
2\disabled\size=1
2\disabled\1\d=Update@262144
2\disabled\1\d\default=false
"""#

private func edenSection(_ section: String, in ini: String) -> [String] {
    let lines = ini.split(whereSeparator: \.isNewline)
    guard let header = lines.firstIndex(where: { $0 == "[\(section)]" }) else { return [] }
    return lines.dropFirst(header + 1).prefix { !$0.hasPrefix("[") }.map(String.init)
}
