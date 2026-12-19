import Foundation

enum NoCashDSSave {
    private static let magic = Data("NocashGbaBackupMediaSavDataFile".utf8)
    private static let rawStart = 0x4C
    private static let compressedStart = 0x50
    private static let maximumSize = 64 * 1024 * 1024

    static func recognizes(_ bytes: Data) -> Bool {
        bytes.starts(with: magic)
    }

    static func decode(_ bytes: Data, expectedSize: Int) throws -> Data {
        guard expectedSize > 0, expectedSize <= maximumSize, bytes.count >= rawStart,
              recognizes(bytes) else { throw MacCartridgeSaveError.noCashIncomplete }

        return try bytes.withUnsafeBytes { input in
            guard input[0x1F] == 0x1A,
                  input[0x40..<0x44].elementsEqual("SRAM".utf8) else { throw MacCartridgeSaveError.noCashIncomplete }
            let method = littleEndianWord(input, at: 0x44)
            let length = littleEndianWord(input, at: 0x48)
            var output = Data(repeating: 0xFF, count: expectedSize)

            switch method {
            case 0:
                guard length > 0, length <= maximumSize, length <= input.count - rawStart
                else { throw MacCartridgeSaveError.noCashIncomplete }
                let start = rawPayloadStart(input, length: length)
                let copied = min(length, expectedSize)
                guard input[(start + copied)..<(start + length)].allSatisfy({ $0 == 0xFF })
                else { throw MacCartridgeSaveError.noCashExceedsCapacity }
                output.replaceSubrange(0..<copied, with: input[start..<(start + copied)])
            case 1:
                guard input.count >= compressedStart, length > 0, length <= input.count - compressedStart
                else { throw MacCartridgeSaveError.noCashIncomplete }
                let unpackedSize = littleEndianWord(input, at: rawStart)
                guard unpackedSize > 0, unpackedSize <= maximumSize, length <= unpackedSize * 2 + 1
                else { throw MacCartridgeSaveError.noCashIncomplete }
                let stream = UnsafeRawBufferPointer(rebasing: input[compressedStart..<(compressedStart + length)])
                try expand(stream, declaredSize: unpackedSize, into: &output)
            default:
                throw MacCartridgeSaveError.noCashUnsupportedCompression
            }
            return output
        }
    }

    private static func rawPayloadStart(_ input: UnsafeRawBufferPointer, length: Int) -> Int {
        // The current DeSmuME importer uses 0x4C. The original format notes
        // also describe a layout with a payload offset word at 0x4C.
        let fixedEnd = rawStart + length
        guard fixedEnd < input.count, input.count >= compressedStart,
              !input[fixedEnd...].starts(with: "LIFF".utf8) else { return rawStart }
        let offset = littleEndianWord(input, at: rawStart)
        guard offset >= compressedStart, offset <= input.count,
              length <= input.count - offset else { return rawStart }
        let end = offset + length
        return end == input.count || input[end...].starts(with: "LIFF".utf8) ? offset : rawStart
    }

    private static func expand(_ stream: UnsafeRawBufferPointer, declaredSize: Int, into output: inout Data) throws {
        try output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) in
            var cursor = 0
            var written = 0
            while cursor < stream.count {
                let control = Int(stream[cursor])
                cursor += 1
                if control == 0 {
                    guard written == declaredSize, stream[cursor...].allSatisfy({ $0 == 0 })
                    else { throw MacCartridgeSaveError.noCashIncomplete }
                    return
                }

                if control < 0x80 {
                    guard control <= stream.count - cursor, control <= declaredSize - written
                    else { throw MacCartridgeSaveError.noCashIncomplete }
                    let copied = min(control, max(0, destination.count - written))
                    guard stream[(cursor + copied)..<(cursor + control)].allSatisfy({ $0 == 0xFF })
                    else { throw MacCartridgeSaveError.noCashExceedsCapacity }
                    if copied > 0 {
                        let source = UnsafeRawBufferPointer(rebasing: stream[cursor..<(cursor + copied)])
                        UnsafeMutableRawBufferPointer(rebasing: destination[written..<(written + copied)])
                            .copyMemory(from: source)
                    }
                    cursor += control
                    written += control
                } else {
                    let fieldSize = control == 0x80 ? 3 : 1
                    guard fieldSize <= stream.count - cursor else { throw MacCartridgeSaveError.noCashIncomplete }
                    let count = control == 0x80
                        ? Int(stream[cursor + 1]) | (Int(stream[cursor + 2]) << 8)
                        : control - 0x80
                    guard count > 0, count <= declaredSize - written else { throw MacCartridgeSaveError.noCashIncomplete }
                    let value = stream[cursor]
                    let copied = min(count, max(0, destination.count - written))
                    guard copied == count || value == 0xFF else { throw MacCartridgeSaveError.noCashExceedsCapacity }
                    if copied > 0, let start = destination.baseAddress {
                        memset(start.advanced(by: written), Int32(value), copied)
                    }
                    cursor += fieldSize
                    written += count
                }
            }
            throw MacCartridgeSaveError.noCashIncomplete
        }
    }

    private static func littleEndianWord(_ input: UnsafeRawBufferPointer, at offset: Int) -> Int {
        Int(UInt32(littleEndian: input.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
    }
}
