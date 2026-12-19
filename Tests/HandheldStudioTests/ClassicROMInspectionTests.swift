import Foundation
import ROMCatalog
import Testing

@Suite
struct ClassicROMInspectionTests {
    @Test
    func detectsClassicExtensionsBeforeAFileIsAvailable() {
        let folder = temporaryFolder()
        let extensions: [(String, ROMPlatform)] = [
            ("GB", .gb), ("GbC", .gbc), ("gba", .gba), ("NDS", .nds),
        ]
        for (suffix, expected) in extensions {
            #expect(ROMPlatform.detectClassic(at: folder.appending(path: "Game.\(suffix)")) == expected)
        }
        for suffix in ["3ds", "nsp", "zip"] {
            #expect(ROMPlatform.detectClassic(at: folder.appending(path: "Game.\(suffix)")) == nil)
        }
    }

    @Test(arguments: [UInt8(0x80), UInt8(0xc0)])
    func colorFlagClassifiesTheCartridgeIndependentlyOfStrictValidation(_ flag: UInt8) throws {
        let folder = temporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cartridge = folder.appending(path: "Game.GB")
        var bytes = Data(repeating: 0, count: 0x150)
        bytes[0x143] = flag
        try bytes.write(to: cartridge)

        #expect(ROMPlatform.detectClassic(at: cartridge) == .gbc)
        #expect(ROMInspection.inspect(cartridge)?.platform == .gbc)
        #expect(ROMInspection.inspect(cartridge)?.header == .invalid)

        bytes[0x14d] = flag == 0x80 ? 0x67 : 0x27
        try bytes.write(to: cartridge)
        let valid = try #require(ROMInspection.inspect(cartridge))
        #expect(valid.platform == .gbc)
        #expect(valid.header == .valid)
        #expect(valid.identity?.kind == .sha1)
    }

    @Test
    func preservesTheExtensionWhenTheColorFlagCannotBeRead() throws {
        let folder = temporaryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let gameBoy = folder.appending(path: "Short.gb")
        let gameBoyColor = folder.appending(path: "Short.gbc")
        try Data([0x80]).write(to: gameBoy)
        try Data([0x80]).write(to: gameBoyColor)

        #expect(ROMPlatform.detectClassic(at: gameBoy) == .gb)
        #expect(ROMPlatform.detectClassic(at: gameBoyColor) == .gbc)
        #expect(ROMInspection.inspect(gameBoy)?.header == .invalid)
        #expect(ROMInspection.inspect(gameBoyColor)?.header == .invalid)
    }

    private func temporaryFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }
}
