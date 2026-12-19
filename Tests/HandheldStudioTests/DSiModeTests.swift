import Foundation
import ROMCatalog
import Testing
@testable import HandheldStudio

@Test
func dsiCartridgeDistinguishesDSFullTWLAndTruncatedTWL() throws {
    let fixture = try DSiModeFixture()
    defer { fixture.remove() }
    let rom = fixture.profile.rom
    #expect(DSiCartridge.inspect(rom)?.mode == .enhanced)
    #expect(DSiCartridge.inspect(rom)?.hasDSiProgram == true)

    var bytes = try Data(contentsOf: rom)
    bytes[0x12] = 3
    try bytes.write(to: rom)
    #expect(DSiCartridge.inspect(rom)?.mode == .exclusive)
    #expect(DSiCartridge.inspect(rom)?.hasDSiProgram == true)

    try bytes.prefix(0x904).write(to: rom)
    #expect(DSiCartridge.inspect(rom)?.hasDSiProgram == false)
    try bytes.prefix(0x140).write(to: rom)
    #expect(DSiCartridge.inspect(rom)?.hasDSiProgram == false)
    #expect(throws: DSiGameProfile.Issue.incompleteCartridge) { try fixture.profile.prepare() }
    #expect(!FileManager.default.fileExists(atPath: fixture.profile.directory.path))

    bytes[0x12] = 0
    try bytes.write(to: rom)
    #expect(DSiCartridge.inspect(rom) == nil)
}

@Test
func dsiProfileSeedsOnceAndAdoptsOnlyItsOwnCompletedSave() throws {
    let fixture = try DSiModeFixture()
    defer { fixture.remove() }
    let profile = fixture.profile
    let original = Data(repeating: 0x7E, count: 512 * 1024)
    let updated = Data(repeating: 0x91, count: original.count)
    let dsiProgress = Data(repeating: 0x5E, count: original.count)

    try profile.prepare(bootingGame: false)
    #expect(!profile.hasDSiSave)
    #expect(!FileManager.default.fileExists(atPath: profile.stagedCartridge.path))
    try FileManager.default.createDirectory(at: profile.dsSave.deletingLastPathComponent(), withIntermediateDirectories: true)
    try original.write(to: profile.dsSave)
    try profile.prepare(bootingGame: false)
    #expect(!profile.hasDSiSave)
    try profile.prepare()
    #expect(try Data(contentsOf: profile.dsiSave) == original)
    #expect(profile.stagedCartridge.lastPathComponent == profile.rom.lastPathComponent)
    var cartridge = try Data(contentsOf: profile.rom)
    #expect(try Data(contentsOf: profile.stagedCartridge) == cartridge)
    cartridge[0xA00] = 0x4C
    try cartridge.write(to: profile.rom, options: .atomic)
    try dsiProgress.write(to: profile.dsiSave)
    try updated.write(to: profile.dsSave)
    try profile.prepare()
    #expect(try Data(contentsOf: profile.stagedCartridge) == cartridge)
    #expect(try Data(contentsOf: profile.dsiSave) == dsiProgress)

    var lock: SaveProfileAccess? = try SaveProfileAccess(profile.directory)
    withExtendedLifetime(lock) {
        #expect(throws: StudioError.self) { try profile.prepare() }
        #expect(throws: StudioError.self) { try profile.adopt() }
    }
    lock = nil
    #expect(try Data(contentsOf: profile.dsSave) == updated)

    let backup = try #require(try profile.adopt())
    #expect(try Data(contentsOf: backup) == updated)
    #expect(try Data(contentsOf: profile.dsSave) == dsiProgress)
    #expect(try Data(contentsOf: profile.dsiSave) == dsiProgress)
    #expect(try profile.adopt() == nil)

    try Data([1, 2, 3]).write(to: profile.dsiSave)
    #expect(throws: DSiGameProfile.Issue.saveSizeMismatch(expected: dsiProgress.count, actual: 3)) {
        try profile.adopt()
    }
    #expect(try Data(contentsOf: profile.dsSave) == dsiProgress)
}

@Test
func dsiProfileDistinguishesMissingAndInvalidSaves() throws {
    let fixture = try DSiModeFixture()
    defer { fixture.remove() }
    let profile = fixture.profile
    try profile.prepare(bootingGame: false)
    #expect(throws: DSiGameProfile.Issue.missingDSiSave) { try profile.adopt() }

    try Data().write(to: profile.dsiSave)
    #expect(throws: DSiGameProfile.Issue.invalidSave(profile.dsiSave)) { try profile.adopt() }
    #expect(!profile.hasDSiSave)
    #expect(!profile.hasDSSave)
}

@Test @MainActor
func dsiCompanionReportsMissingAndUnsupportedMacOS() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "HandheldDSiCompanion-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let studio = root.appending(path: "Studio.app", directoryHint: .isDirectory)
    #expect(throws: DSiCompanion.Issue.notBundled) { try DSiCompanion.application(in: studio).get() }

    let contents = studio.appending(path: "Contents/Helpers/melonDS DSi.app/Contents", directoryHint: .isDirectory)
    let executable = contents.appending(path: "MacOS/melonDS")
    try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    let info: [String: Any] = [
        "CFBundleIdentifier": "test.handheld.dsi.\(UUID().uuidString.lowercased())",
        "CFBundleExecutable": "melonDS",
        "CFBundlePackageType": "APPL",
        "HandheldStudioDSICompanionVersion": 1,
        "LSMinimumSystemVersion": "999.42.1"
    ]
    let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try plist.write(to: contents.appending(path: "Info.plist"))
    #expect(throws: DSiCompanion.Issue.unsupportedMacOS(minimumVersion: "999.42.1")) {
        try DSiCompanion.application(in: studio).get()
    }
}

@Test
func dsiAlertsPreserveProfileAndCompanionDiagnostics() {
    let file = URL(fileURLWithPath: "/private/tmp/private-save-100%.sav")
    let issues: [(any Error, String)] = [
        (DSiGameProfile.Issue.cartridgeChangedDuringCopy, "复制过程中卡带文件发生变更。请重新打开 DSi 模式。"),
        (DSiGameProfile.Issue.incompleteCartridge, "这份卡带缺少完整的 DSi 程序。请选择含 DSi 区域的完整卡带备份。"),
        (DSiGameProfile.Issue.missingDSiSave, "这个游戏还没有 DSi 存档。"),
        (DSiGameProfile.Issue.saveSizeMismatch(expected: 512 * 1024, actual: 3), "DSi 存档的大小与当前 DS 进度不匹配。"),
        (DSiGameProfile.Issue.saveChanged(file), "DS 存档正在变更。请退出游戏后重试。"),
        (DSiGameProfile.Issue.invalidSave(file), "无法读取 DS 存档。请选择游戏生成的有效存档。"),
        (DSiCompanion.Issue.notBundled, "请使用包含 melonDS DSi 的打包版 Handheld Studio。"),
        (DSiCompanion.Issue.unsupportedMacOS(minimumVersion: "999.42.1"), "随附的 melonDS DSi 需要 macOS 999.42.1 或更新版本。")
    ]
    for (issue, expected) in issues {
        #expect(!(issue is LocalizedError))
        #expect(RuntimeAlerts.message(for: issue) == expected)
    }
    #expect(RuntimeAlerts.dsiIncompleteCartridgeNote == "卡带的 DSi 程序不完整。请用完整备份重新导入此游戏。")
}

private struct DSiModeFixture {
    let root: URL
    let profile: DSiGameProfile

    init() throws {
        let files = FileManager.default
        root = files.temporaryDirectory.appending(path: "HandheldDSi-\(UUID())", directoryHint: .isDirectory)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let rom = root.appending(path: "TWL Test – 2.nds")
        var bytes = Data(count: 0x1000)
        bytes[0x12] = 2
        bytes[0x1C1] = 8 // ARM9i at 0x800.
        bytes[0x1CC] = 16
        bytes[0x1D1] = 9 // ARM7i at 0x900.
        bytes[0x1DC] = 16
        try bytes.write(to: rom)
        let game = Game(id: UUID(), url: rom, platform: .ds, dsSaveProfile: UUID())
        profile = DSiGameProfile(game: game, paths: StudioPaths(data: root))
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
