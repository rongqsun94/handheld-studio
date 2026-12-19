import Foundation

enum DeSmuMESave {
    private static let cookie = Data("|-DESMUME SAVE-|".utf8)
    private static let footerNote = Data("|<--Snip above here to create a raw sav by excluding this DeSmuME savedata footer:".utf8)
    private static let footerSize = 6 * MemoryLayout<UInt32>.size + cookie.count
    private static let capacities: Set<Int> = [
        512, 8 * 1024, 32 * 1024, 64 * 1024, 256 * 1024, 512 * 1024,
        1 * 1024 * 1024, 2 * 1024 * 1024, 4 * 1024 * 1024, 8 * 1024 * 1024,
        16 * 1024 * 1024, 32 * 1024 * 1024, 64 * 1024 * 1024
    ]

    static func recognizes(_ bytes: Data) -> Bool {
        bytes.suffix(cookie.count).elementsEqual(cookie)
    }

    static func decode(_ bytes: Data, expectedSize: Int) throws -> Data {
        guard bytes.count >= footerSize, recognizes(bytes) else {
            throw MacCartridgeSaveError.deSmuMEIncompleteFooter
        }
        let footerStart = bytes.count - footerSize
        let footer = bytes.withUnsafeBytes { buffer in
            let written = UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: footerStart, as: UInt32.self))
            let padded = UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: footerStart + 4, as: UInt32.self))
            let version = UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: footerStart + 20, as: UInt32.self))
            return (written: Int(written), padded: Int(padded), version: version)
        }
        guard footer.version == 0 else {
            throw MacCartridgeSaveError.deSmuMEUnsupportedVersion
        }
        guard capacities.contains(footer.padded), footer.written <= footer.padded,
              footer.padded <= footerStart else {
            throw MacCartridgeSaveError.deSmuMEInvalidRecordedSize
        }
        let noteLength = footerStart - footer.padded
        if noteLength != 0 {
            let note = bytes.dropFirst(footer.padded).prefix(noteLength)
            guard noteLength == footerNote.count, note.elementsEqual(footerNote) else {
                throw MacCartridgeSaveError.deSmuMEFooterPositionMismatch
            }
        }

        guard capacities.contains(expectedSize) else {
            throw MacCartridgeSaveError.sizeMismatch
        }
        let payload = bytes.prefix(footer.padded)
        // A smaller auto-detected chip can be expanded using erased bytes. When
        // shrinking, both the written range and the actual bytes must fit.
        guard footer.written <= expectedSize,
              payload.dropFirst(expectedSize).allSatisfy({ $0 == 0xff }) else {
            throw MacCartridgeSaveError.deSmuMEExceedsCapacity
        }
        var raw = Data(payload.prefix(expectedSize))
        if raw.count < expectedSize {
            raw.append(Data(repeating: 0xff, count: expectedSize - raw.count))
        }
        return raw
    }
}
