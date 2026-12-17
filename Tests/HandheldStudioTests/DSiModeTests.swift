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
    #expect(throws: StudioError.self) { try fixture.profile.prepare() }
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
    #expect(throws: StudioError.self) { try profile.adopt() }
    #expect(try Data(contentsOf: profile.dsSave) == dsiProgress)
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
