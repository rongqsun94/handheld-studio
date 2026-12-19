import CryptoKit
import Foundation

struct CartridgePatchChecksum: Codable, Hashable, Sendable {
    enum Issue: Error, Equatable, Sendable {
        case invalidHex
        case mismatch(algorithm: Algorithm, actual: String)
    }

    enum Algorithm: String, Codable, CaseIterable, Sendable {
        case crc32, md5, sha1, sha256

        var label: String {
            switch self {
            case .crc32: "CRC32"
            case .md5: "MD5"
            case .sha1: "SHA-1"
            case .sha256: "SHA-256"
            }
        }

        var digits: Int {
            switch self {
            case .crc32: 8
            case .md5: 32
            case .sha1: 40
            case .sha256: 64
            }
        }

        func digest(read: ((Data) throws -> Void) throws -> Void) throws -> String {
            switch self {
            case .crc32:
                var crc = UInt32(0)
                try read { chunk in
                    crc = try chunk.withUnsafeBytes { try CartridgePatch.crc32($0, count: $0.count, seed: crc) }
                }
                return String(format: "%08X", crc)
            case .md5: return try hash(Insecure.MD5(), read: read)
            case .sha1: return try hash(Insecure.SHA1(), read: read)
            case .sha256: return try hash(SHA256(), read: read)
            }
        }

        private func hash<H: HashFunction>(_ algorithm: H, read: ((Data) throws -> Void) throws -> Void) throws -> String {
            var hash = algorithm
            try read { chunk in
                try Task.checkCancellation()
                hash.update(data: chunk)
            }
            return CartridgePatchChecksum.hex(hash.finalize())
        }
    }

    let algorithm: Algorithm
    let value: String

    static func parse(_ text: String) throws -> Self? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        let hasHexPrefix = trimmed.prefix(2).lowercased() == "0x"
        let value = hasHexPrefix ? String(trimmed.dropFirst(2)) : trimmed
        guard let algorithm = Algorithm.allCases.first(where: { $0.digits == value.utf8.count }),
              !hasHexPrefix || algorithm == .crc32,
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            throw Issue.invalidHex
        }
        return Self(algorithm: algorithm, value: value.uppercased())
    }

    func verify(sha256: String, read: ((Data) throws -> Void) throws -> Void) throws {
        let actual = try algorithm == .sha256 ? sha256 : algorithm.digest(read: read)
        guard actual == value else {
            throw Issue.mismatch(algorithm: algorithm, actual: actual)
        }
    }

    static func hex(_ digest: some Sequence<UInt8>) -> String {
        digest.map { String(format: "%02X", $0) }.joined()
    }
}

struct CartridgePatchReceipt: Codable, Hashable, Sendable {
    let format: String
    let baseName: String
    let patchName: String
    let baseSHA256: String
    let patchSHA256: String
    let resultSHA256: String
    let expectedBase: CartridgePatchChecksum?

    func addsVerification(to previous: Self?) -> Bool {
        guard let previous else { return true }
        return previous.expectedBase == nil && expectedBase != nil && previous.baseSHA256 == baseSHA256
            && previous.patchSHA256 == patchSHA256 && previous.resultSHA256 == resultSHA256
    }
}
