import Foundation
import Testing
@testable import HandheldStudio
@testable import ModernPlatforms

@Test
func switchModFoldersFollowTheSelectedEnginesEffectiveProfile() throws {
    let files = FileManager.default
    let workspace = files.temporaryDirectory.appending(path: "SwitchModProfiles-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: workspace) }
    let apps = workspace.appending(path: "Apps", directoryHint: .isDirectory)
    let eden = apps.appending(path: "eden.app", directoryHint: .isDirectory)
    let ryubing = apps.appending(path: "Ryujinx.app", directoryHint: .isDirectory)
    let home = workspace.appending(path: "Home", directoryHint: .isDirectory)
    let data = workspace.appending(path: "Data", directoryHint: .isDirectory)
    let config = workspace.appending(path: "Config/eden", directoryHint: .isDirectory)
    let customMods = apps.appending(path: "Custom Mods", directoryHint: .isDirectory)
    for folder in [eden, ryubing, data, config, customMods] {
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let ini = config.appending(path: "qt-config.ini")
    try "[data%20storage]\nLOAD_DIRECTORY = \"Custom Mods\"\nload_directory\\default=true\n"
        .write(to: ini, atomically: true, encoding: .utf8)
    let separateProfile = workspace.appending(path: "Studio Homebrew", directoryHint: .isDirectory)
    let original = workspace.appending(path: "Original.nro")
    let retail = workspace.appending(path: "Cartridge.xci")
    for file in [original, retail] { try Data([0]).write(to: file) }

    let environment = ["XDG_DATA_HOME": data.path, "XDG_CONFIG_HOME": config.deletingLastPathComponent().path]
    let edenProfile = try #require(SwitchSystemProfile(engine: .eden, application: eden, environment: environment, home: home))
    #expect(edenProfile.modRoot.path == customMods.resolvingSymlinksInPath().path)
    let titleID = "0100000012Ab1000"
    let edenShelf = try SwitchModShelf(modRoot: edenProfile.modRoot, engine: .eden, titleID: titleID)
    #expect(edenShelf.installedFolder.lastPathComponent == "0100000012AB1000")

    try "[Data%20Storage]\nload_directory=Missing\n".write(to: ini, atomically: true, encoding: .utf8)
    let edenDefault = try #require(SwitchSystemProfile(engine: .eden, application: eden, environment: environment, home: home))
    #expect(edenDefault.modRoot.path == data.appending(path: "eden/load").path)

    let ryubingProfile = try #require(SwitchSystemProfile(engine: .ryubing, application: ryubing, environment: [:],
                                                        home: home, game: original, ryubingHomebrewProfile: separateProfile))
    #expect(ryubingProfile.modRoot.path == separateProfile.appending(path: "mods/contents").path)
    let ryubingShelf = try SwitchModShelf(modRoot: ryubingProfile.modRoot, engine: .ryubing, titleID: titleID)
    #expect(ryubingShelf.installedFolder.lastPathComponent == "0100000012ab1000")
    #expect(try ModernLauncher.launchArguments(for: original, engine: .ryubing, profile: ryubingProfile.directory).contains(separateProfile.path))

    let retailProfile = try #require(SwitchSystemProfile(engine: .ryubing, application: ryubing, environment: [:],
                                                        home: home, game: retail, ryubingHomebrewProfile: separateProfile))
    #expect(retailProfile.modRoot.path == home.appending(path: "Library/Application Support/Ryujinx/mods/contents").path)
}

@Test
func switchModsCanBeInstalledDisabledAndRestoredWithoutOverwriting() throws {
    let files = FileManager.default
    let workspace = files.temporaryDirectory.appending(path: "SwitchModLifecycle-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: workspace) }
    let source = workspace.appending(path: "Downloads/Character Colors", directoryHint: .isDirectory)
    let sourceRomFS = source.appending(path: "RomFS/textures", directoryHint: .isDirectory)
    let existing = workspace.appending(path: "Other Download/CHARACTER COLORS/romfs", directoryHint: .isDirectory)
    for folder in [sourceRomFS, existing] {
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let texture = Data([7, 18, 42])
    let sourceFile = sourceRomFS.appending(path: "banner.bin")
    try texture.write(to: sourceFile)
    try Data([70]).write(to: existing.appending(path: "banner.bin"))
    let instructions = source.appending(path: "Readme.txt")
    try Data("Readme".utf8).write(to: instructions)

    let modRoot = workspace.appending(path: "Data/eden/load", directoryHint: .isDirectory)
    let shelf = try SwitchModShelf(modRoot: modRoot, engine: .eden, titleID: "0100000012AB1000")
    #expect(try shelf.mods().isEmpty)
    try shelf.install(from: source)
    let installed = try #require(try shelf.mods().first)
    let relativeFile = "romfs/textures/banner.bin"
    #expect(installed.installed)
    #expect(installed.name == "Character Colors")
    #expect(try Data(contentsOf: installed.url.appending(path: relativeFile)) == texture)
    #expect(!files.fileExists(atPath: installed.url.appending(path: "Readme.txt").path))
    #expect(throws: SwitchModShelf.Issue.nameInUse("CHARACTER COLORS")) {
        try shelf.install(from: existing.deletingLastPathComponent())
    }

    try shelf.setInstalled(false, for: installed)
    let disabled = try #require(try shelf.mods().first)
    #expect(!disabled.installed)
    #expect(!files.fileExists(atPath: installed.url.path))
    #expect(try Data(contentsOf: disabled.url.appending(path: relativeFile)) == texture)
    #expect(throws: SwitchModShelf.Issue.nameInUse("Character Colors")) { try shelf.install(from: source) }

    let conflict = installed.url.appending(path: "romfs/textures", directoryHint: .isDirectory)
    let conflictingData = Data([99])
    try files.createDirectory(at: conflict, withIntermediateDirectories: true)
    try conflictingData.write(to: conflict.appending(path: "banner.bin"))
    #expect(throws: SwitchModShelf.Issue.nameInUse("Character Colors")) {
        try shelf.setInstalled(true, for: disabled)
    }
    #expect(try Data(contentsOf: conflict.appending(path: "banner.bin")) == conflictingData)
    #expect(try Data(contentsOf: disabled.url.appending(path: relativeFile)) == texture)

    try files.removeItem(at: installed.url)
    try shelf.setInstalled(true, for: disabled)
    let restored = try #require(try shelf.mods().first)
    #expect(restored.installed)
    #expect(try Data(contentsOf: restored.url.appending(path: relativeFile)) == texture)
    #expect(try Data(contentsOf: sourceFile) == texture)
    #expect(try String(contentsOf: instructions, encoding: .utf8) == "Readme")
}

@Test
func switchModImportRejectsASymbolicLinkInALayer() throws {
    let files = FileManager.default
    let workspace = files.temporaryDirectory.appending(path: "SwitchModLinks-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: workspace) }
    let source = workspace.appending(path: "Download", directoryHint: .isDirectory)
    let nested = source.appending(path: "romfs/data", directoryHint: .isDirectory)
    try files.createDirectory(at: nested, withIntermediateDirectories: true)
    let externalFile = workspace.appending(path: "ExternalFile")
    let contents = Data([3, 2, 1])
    try contents.write(to: externalFile)
    try files.createSymbolicLink(at: nested.appending(path: "external.bin"), withDestinationURL: externalFile)

    let shelf = try SwitchModShelf(modRoot: workspace.appending(path: "mods/contents"), engine: .ryubing,
                                   titleID: "0100000012ab1000")
    #expect(throws: SwitchModShelf.Issue.unsupportedFile) { try shelf.install(from: source) }
    #expect(try shelf.mods().isEmpty)
    #expect(!files.fileExists(atPath: shelf.installedFolder.path))
    #expect(try Data(contentsOf: externalFile) == contents)
}

@Test
func switchModAlertsPreserveNamesAndSystemDiagnostics() {
    let name = "Palette 100% %@"
    let issue: any Error = SwitchModShelf.Issue.nameInUse(name)
    let duplicateLayer: any Error = SwitchModShelf.Issue.duplicateContentFolder("romfs")
    let systemError = POSIXError(.EACCES)
    #expect(RuntimeAlerts.message(for: issue) == "已存在同名模组「\(name)」。请为新模组换一个文件夹名。")
    #expect(RuntimeAlerts.message(for: duplicateLayer) == "模组中有多个同名的 romfs 子目录。")
    #expect(RuntimeAlerts.message(for: systemError) == systemError.localizedDescription)
}

@Test @MainActor
func switchModTitleIDsAreStoredByGameAndEngine() throws {
    let files = FileManager.default
    let workspace = files.temporaryDirectory.appending(path: "SwitchModIDs-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: workspace) }
    try files.createDirectory(at: workspace, withIntermediateDirectories: true)
    let first = workspace.appending(path: "First.xci")
    let second = workspace.appending(path: "Second.xci")
    for file in [first, second] { try Data([0]).write(to: file) }
    let paths = StudioPaths(data: workspace)
    let library = Library(paths: paths)
    let selected = try #require(try library.insert([first]))
    let other = try #require(try library.insert([second]))
    try library.setSwitchModTitleID(" 0100000012ab1000 ", engine: .eden, for: selected)
    try library.setSwitchModTitleID("0100000012ab2000", engine: .ryubing, for: selected)
    try library.setSwitchModTitleID("invalid", engine: .ryubing, for: selected)
    _ = try library.insert([first])

    let reopened = Library(paths: paths)
    #expect(reopened.games.first { $0.id == selected.id }?.switchModTitleIDs ==
            ["eden": "0100000012AB1000", "ryubing": "0100000012AB2000"])
    #expect(reopened.games.first { $0.id == other.id }?.switchModTitleIDs == nil)
}
