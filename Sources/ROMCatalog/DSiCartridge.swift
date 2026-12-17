import Foundation

public struct DSiCartridge: Equatable, Sendable {
    public enum Mode: UInt8, Sendable {
        case enhanced = 2
        case exclusive = 3
    }

    public let mode: Mode
    public let hasDSiProgram: Bool

    public static func inspect(_ url: URL) -> DSiCartridge? {
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 0x1E0), header.count > 0x12,
              let mode = Mode(rawValue: header[0x12]), let length = try? file.seekToEnd() else { return nil }

        func componentFits(offset: Int, size: Int) -> Bool {
            guard header.count >= size + 4 else { return false }
            let start = UInt64(littleEndianWord(at: offset, in: header))
            let count = UInt64(littleEndianWord(at: size, in: header))
            return start >= UInt64(header.count) && count > 0 && start + count <= length
        }

        return Self(mode: mode, hasDSiProgram: componentFits(offset: 0x1C0, size: 0x1CC)
            && componentFits(offset: 0x1D0, size: 0x1DC))
    }

    private static func littleEndianWord(at start: Int, in bytes: Data) -> UInt32 {
        UInt32(bytes[start]) | (UInt32(bytes[start + 1]) << 8)
            | (UInt32(bytes[start + 2]) << 16) | (UInt32(bytes[start + 3]) << 24)
    }
}
