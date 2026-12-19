import Foundation
import Testing
@testable import HandheldStudio

struct EReaderCardTests {
    @Test
    func linksJapanesePokemonToTheJapanesePlusReader() throws {
        let directory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                     appropriateFor: FileManager.default.temporaryDirectory,
                                                     create: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let japanese = try cartridge("PSAJ", in: directory)
        let american = try cartridge("PSAE", in: directory)
        let original = try cartridge("PEAJ", in: directory)
        for code in ["AXVJ", "AXPJ", "BPRJ", "BPGJ", "BPEJ"] {
            let game = try cartridge(code, in: directory)
            #expect(EReaderCartridge.canLink(japanese, to: game))
            #expect(!EReaderCartridge.canLink(american, to: game))
            #expect(!EReaderCartridge.canLink(original, to: game))
            #expect(EReaderCartridge.sharesGameSave(game))
        }
        let otherRegion = try cartridge("AXVE", in: directory)
        let otherGame = try cartridge("BPPJ", in: directory)
        #expect(EReaderCartridge.canLink(american, to: otherRegion))
        #expect(EReaderCartridge.canLink(japanese, to: otherGame))
        #expect(EReaderCartridge.canLink(american, to: otherGame))
    }

    @Test @MainActor
    func rejectsWrongRegionBeforePreparingEitherGameSave() async throws {
        let directory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                     appropriateFor: FileManager.default.temporaryDirectory,
                                                     create: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let game = try cartridge("BPEJ", in: directory)
        let american = try cartridge("PSAE", in: directory)
        let paths = StudioPaths(data: directory.appending(path: "Studio", directoryHint: .isDirectory))
        let runtime = Runtime(paths: paths)
        let gameSave = paths.classicBatteryURL(game)
        let readerSave = paths.classicBatteryURL(american)
        let gameProgress = Data(repeating: 0x24, count: 128 * 1024)
        let readerProgress = Data(repeating: 0xcf, count: 128 * 1024)
        for (file, progress) in [(gameSave, gameProgress), (readerSave, readerProgress)] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try progress.write(to: file)
        }

        do {
            try await runtime.openInBackground(game, link: CableLinkRequest(opponent: american, firstSave: nil,
                                                                            secondSave: nil, eReader: true))
            Issue.record("An American reader accepted the Japanese cartridge.")
        } catch {
            #expect(error as? MacLaunchError == .requiresJapaneseEReader)
            #expect(RuntimeAlerts.message(for: error) == "这款日版宝可梦需要日版 Card e-Reader+ 联机。")
        }
        #expect(runtime.game == nil)
        #expect(!FileManager.default.fileExists(atPath: paths.linkDirectory(.gameBoyAdvance, game, with: american).path))
        #expect(try Data(contentsOf: gameSave) == gameProgress)
        #expect(try Data(contentsOf: readerSave) == readerProgress)
    }

    @Test(arguments: [639, 989])
    func bitmapNormalizesBothOrientationsAndPaletteOrders(width: Int) throws {
        let stride = ((width + 31) / 32) * 4
        var dots = Data(repeating: 0, count: 44 * stride)
        dots[2 * stride + 4] = 0x42
        dots[31 * stride + 17] = 0x98
        for topDown in [false, true] {
            for firstIsBlack in [false, true] {
                let file = bitmap(pixels: dots, width: width, topDown: topDown, firstIsBlack: firstIsBlack)
                #expect(try EReaderCard.bitmapStrip(file) == dots)
                #expect(throws: StudioError.self) { try EReaderCard.bitmapStrip(Data(file.dropLast())) }
                var badHeader = file
                badHeader[28] = 24
                #expect(throws: StudioError.self) { try EReaderCard.bitmapStrip(badHeader) }
            }
        }
    }

    private func cartridge(_ code: String, in directory: URL) throws -> Game {
        let url = directory.appending(path: "\(code).gba")
        var header = Data(repeating: 0, count: 0xc0)
        header.replaceSubrange(0xac..<0xb0, with: code.utf8)
        header[0xb2] = 0x96
        header[0xbd] = header[0xa0...0xbc].reduce(UInt8(0) &- 0x19) { $0 &- $1 }
        try header.write(to: url)
        return Game(id: UUID(), url: url, platform: .gba)
    }

    private func bitmap(pixels: Data, width: Int, topDown: Bool, firstIsBlack: Bool) -> Data {
        let offset: UInt32 = 62
        let stride = pixels.count / 44
        var bmp = Data(repeating: 0, count: Int(offset))
        func writeWord(_ offset: Int, _ value: UInt32) {
            for byte in 0..<4 { bmp[offset + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
        }
        bmp[0] = 0x42
        bmp[1] = 0x4d
        writeWord(2, offset + UInt32(pixels.count))
        writeWord(10, offset)
        writeWord(14, 40)
        writeWord(18, UInt32(width))
        writeWord(22, UInt32(bitPattern: topDown ? -44 : 44))
        bmp[26] = 1
        bmp[28] = 1
        let white = firstIsBlack ? 58 : 54
        for channel in 0..<3 { bmp[white + channel] = 255 }
        let mask: UInt8 = firstIsBlack ? 0xff : 0
        for row in 0..<44 {
            let start = (topDown ? row : 43 - row) * stride
            bmp.append(contentsOf: pixels[start..<(start + stride)].lazy.map { $0 ^ mask })
        }
        return bmp
    }
}
