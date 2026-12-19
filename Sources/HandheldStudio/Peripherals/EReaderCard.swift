import Foundation
import RetroBridge
import ROMCatalog
import StudioCoreSupport

enum EReaderCartridge {
    static func soloCore(in paths: StudioPaths, enhanced: URL?) throws -> URL {
        if let enhanced, EmulationThread.shared.sync({ rb_probe_ereader_core(enhanced.path) }) {
            return enhanced
        }
        return try paths.core("mgba_ereader_libretro.dylib")
    }

    static func isReader(_ game: Game) -> Bool {
        code(of: game).map { ["PEAJ", "PSAJ", "PSAE"].contains($0) } ?? false
    }

    static func canLink(_ reader: Game, to game: Game? = nil) -> Bool {
        switch code(of: reader) {
        case "PSAJ": true
        case "PSAE": game.map { !requiresJapaneseReader($0) } ?? true
        default: false
        }
    }

    static func requiresJapaneseReader(_ game: Game) -> Bool {
        code(of: game).map { ["AXVJ", "AXPJ", "BPRJ", "BPGJ", "BPEJ"].contains($0) } ?? false
    }

    static func sharesGameSave(_ game: Game) -> Bool {
        code(of: game).map { ["AXV", "AXP", "BPR", "BPG", "BPE"].contains(String($0.prefix(3))) } ?? false
    }

    static func region(of game: Game) -> Character? { code(of: game)?.last }

    private static func code(of game: Game) -> String? {
        guard game.platform == .gba, let identity = ROMInspection.inspect(game.url)?.identity,
              identity.kind == .cartCode else { return nil }
        return identity.value
    }
}

struct EReaderCard: Identifiable, Sendable {
    let id = UUID()
    let name: String
    let bytes: Data

    static let capacity = 16

    init(file: URL) throws {
        let accessed = file.startAccessingSecurityScopedResource()
        defer { if accessed { file.stopAccessingSecurityScopedResource() } }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let count = values.fileSize, (1...65_536).contains(count) else {
            throw StudioError("请选择有效的 e-Reader 点码文件。")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: count + 1), data.count == count else {
            throw StudioError("无法读取完整的 e-Reader 点码文件。")
        }
        name = file.lastPathComponent
        switch file.pathExtension.lowercased() {
        case "raw" where [1872, 2912].contains(data.count): bytes = data
        case "bin" where [1308, 1344, 2076, 2112].contains(data.count): bytes = data
        case "bmp": bytes = try Self.bitmapStrip(data)
        default: throw StudioError("\(name) 的点码格式或文件大小不受支持。请选择单条点码的 RAW、BIN 或黑白 BMP。")
        }
    }

    static func bitmapStrip(_ data: Data) throws -> Data {
        let invalid = StudioError("请选择 639×44 或 989×44 像素的单色 BMP 点码。")
        guard data.count >= 62, data[0] == 0x42, data[1] == 0x4d else { throw invalid }
        func word(_ offset: Int) -> UInt16 {
            UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
        }
        func long(_ offset: Int) -> Int {
            Int(word(offset)) | Int(word(offset + 2)) << 16
        }
        let start = long(10)
        let dibLength = long(14)
        let width = long(18)
        let height = Int(Int32(bitPattern: UInt32(long(22))))
        guard dibLength >= 40, dibLength <= data.count - 22,
              [639, 989].contains(width), height == 44 || height == -44,
              word(26) == 1, word(28) == 1, long(30) == 0 else { throw invalid }
        let palette = 14 + dibLength
        let stride = ((width + 31) / 32) * 4
        guard start >= palette + 8, start <= data.count - 44 * stride else { throw invalid }
        func luminance(_ entry: Int) -> Int {
            let offset = palette + entry * 4
            return 29 * Int(data[offset]) + 150 * Int(data[offset + 1]) + 77 * Int(data[offset + 2])
        }
        let firstColor = luminance(0)
        let secondColor = luminance(1)
        guard firstColor != secondColor else { throw invalid }
        let mask: UInt8 = firstColor < secondColor ? 0xff : 0
        let padding = stride * 8 - width
        var pixels = Data()
        pixels.reserveCapacity(44 * stride)
        for row in 0..<44 {
            let source = start + (height > 0 ? 43 - row : row) * stride
            pixels.append(contentsOf: data[source..<(source + stride)].lazy.map { $0 ^ mask })
            pixels[pixels.count - 1] &= 0xff << padding
        }
        return pixels
    }
}
