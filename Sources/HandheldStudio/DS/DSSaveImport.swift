import Foundation

enum DSSaveImport {
    // The largest supported 64 MiB DS chip plus a container's encoding overhead.
    static let maximumFileSize = 65 * 1024 * 1024

    static func decode(_ bytes: Data, expectedSize: Int) throws -> Data {
        if NoCashDSSave.recognizes(bytes) {
            return try NoCashDSSave.decode(bytes, expectedSize: expectedSize)
        }
        if bytes.count == expectedSize {
            return bytes
        }
        if DeSmuMESave.recognizes(bytes) {
            return try DeSmuMESave.decode(bytes, expectedSize: expectedSize)
        }
        throw MacCartridgeSaveError.unsupportedDSFormatOrSize
    }
}
