import Foundation

public struct ThreeDSGameInspection: Codable, Equatable, Sendable {
    public enum Format: String, Codable, Sendable {
        case ncch, ncsd, cia, homebrew, engineManaged, unknown
    }

    public enum Status: String, Codable, Sendable {
        case clearExecutable, encryptedExecutable, nonExecutable, installableApplication
        case updateOrAddOn, invalid, managedByEngine
    }

    public enum Issue: String, Codable, Sendable, Error {
        case unreadable, invalidHeader, truncated, invalidContent, invalidMetadata
    }

    public private(set) var format: Format
    public private(set) var status: Status = .invalid
    public private(set) var issue: Issue?
    public private(set) var titleID: String?
    public private(set) var productCode: String?
    /// Format version from the NCCH header, or file format version for 3DSX.
    public private(set) var containerVersion: UInt32?
    /// Application revision from the unencrypted NCCH extended header.
    public private(set) var revision: UInt16?
    /// Title version from the CIA title metadata.
    public private(set) var titleVersion: UInt16?
    public private(set) var isEncrypted: Bool?
    public private(set) var isCompressed: Bool?

    /// Examines bounded file metadata. The emulator still determines whether a game boots.
    public static func inspect(_ url: URL) -> Self? {
        let suffix = url.pathExtension.lowercased()
        guard ROMPlatform.fromExtension(suffix) == .threeDS || suffix == "app" else { return nil }
        let format: Format = switch suffix {
        case "cia", "zcia": .cia
        case "3dsx", "z3dsx": .homebrew
        case "bcxi", "bcci": .engineManaged
        default: .unknown
        }
        var result = Self(format: format)

        do {
            try ThreeDSImage.withFile(url) { file in
                let size = file.size
                guard size >= 4 else { throw Issue.truncated }
                if let compressed = file.compressedFormat {
                    result.isCompressed = true
                    result.format = compressed
                }
                if result.format == .engineManaged {
                    result.status = .managedByEngine
                } else {
                    let prefix = try file.read(at: 0, length: min(size, 0x200))
                    try result.inspect(prefix, file: file, size: size)
                    if let compressed = file.compressedFormat, compressed != result.format { throw Issue.invalidHeader }
                }
            }
        } catch {
            result.status = .invalid
            result.issue = error as? Issue ?? .unreadable
        }
        return result
    }

    private mutating func inspect(_ prefix: Data, file: ThreeDSImage, size: UInt64) throws {
        switch format {
        case .cia:
            try inspectCIA(file)
        case .homebrew:
            try inspectHomebrew(prefix, file: file, size: size)
        default:
            guard prefix.count >= 0x104 else { throw Issue.truncated }
            if prefix[0x100..<0x104].elementsEqual("NCSD".utf8) {
                format = .ncsd
                guard prefix.count == 0x200 else { throw Issue.truncated }
                // Trimmed cartridge backups may omit unused capacity. Check the boot partition itself.
                let start = Self.little(prefix[0x120..<0x124]) * 0x200
                let length = Self.little(prefix[0x124..<0x128]) * 0x200
                guard start >= 0x200, length >= 0x200 else { throw Issue.invalidHeader }
                guard start <= size, length <= size - start else { throw Issue.truncated }
                let header = try Self.read(file, at: start, length: 0x200, end: start + length)
                try inspectNCCH(header, file: file, start: start, size: length)
            } else if prefix[0x100..<0x104].elementsEqual("NCCH".utf8) {
                format = .ncch
                try inspectNCCH(prefix, file: file, start: 0, size: size)
            } else {
                throw Issue.invalidHeader
            }
        }
    }

    private mutating func inspectNCCH(_ header: Data, file: ThreeDSImage, start: UInt64, size: UInt64) throws {
        guard header.count == 0x200 else { throw Issue.truncated }
        guard header[0x100..<0x104].elementsEqual("NCCH".utf8) else { throw Issue.invalidHeader }
        titleID = Self.formattedTitleID(Self.little(header[0x118..<0x120]))
        let product = header[0x150..<0x160].prefix { $0 != 0 }
        if !product.isEmpty, product.allSatisfy({ (0x20...0x7E).contains($0) }) {
            productCode = String(decoding: product, as: UTF8.self)
        }
        containerVersion = UInt32(Self.little(header[0x112..<0x114]))
        let encrypted = header[0x18F] & 4 == 0
        isEncrypted = encrypted

        let contentUnits = Self.little(header[0x104..<0x108])
        let proto = contentUnits == size
        let exponent = header[0x18E]
        guard proto || exponent <= 22 else { throw Issue.invalidHeader }
        let unit: UInt64 = proto ? 1 : 0x200 << exponent
        let contentSize = contentUnits * unit
        guard contentSize >= 0x200 else { throw Issue.invalidHeader }
        guard contentSize <= size else { throw Issue.truncated }
        guard header[0x18D] & 2 != 0 else { status = .nonExecutable; return }
        if encrypted { status = .encryptedExecutable; return }

        let exefsOffset = Self.little(header[0x1A0..<0x1A4]) * unit
        let exefsSize = Self.little(header[0x1A4..<0x1A8]) * unit
        guard exefsOffset >= 0x200, exefsSize >= 0x200, exefsOffset <= contentSize,
              exefsSize <= contentSize - exefsOffset else { throw Issue.invalidContent }
        let exefs = try Self.read(file, at: start + exefsOffset, length: 0x200, end: start + contentSize)
        guard let code = stride(from: 0, to: 0x80, by: 0x10).first(where: { entry in
            exefs[entry..<(entry + 8)].prefix { $0 != 0 }.elementsEqual(".code".utf8)
        }) else { throw Issue.invalidContent }
        let codeOffset = Self.little(exefs[(code + 8)..<(code + 12)])
        let codeSize = Self.little(exefs[(code + 12)..<(code + 16)])
        let payload = exefsSize - 0x200
        guard codeSize > 0, codeOffset <= payload, codeSize <= payload - codeOffset else {
            throw Issue.invalidContent
        }
        if Self.little(header[0x180..<0x184]) > 0 || proto {
            guard exefsOffset >= 0xA00 else { throw Issue.invalidContent }
            let version = try Self.read(file, at: start + 0x20E, length: 2, end: start + contentSize)
            revision = UInt16(Self.little(version))
        }
        status = .clearExecutable
    }

    private mutating func inspectHomebrew(_ header: Data, file: ThreeDSImage, size: UInt64) throws {
        guard header.prefix(4).elementsEqual("3DSX".utf8) else { throw Issue.invalidHeader }
        guard size >= 0x2C else { throw Issue.truncated }
        let headerSize = Self.little(header[4..<6])
        let relocSize = Self.little(header[6..<8])
        let codeSize = Self.little(header[16..<20])
        let readOnlySize = Self.little(header[20..<24])
        let dataSize = Self.little(header[24..<28])
        let bssSize = Self.little(header[28..<32])
        guard headerSize >= 0x20, relocSize % 4 == 0, codeSize > 0, bssSize <= dataSize else {
            throw Issue.invalidHeader
        }
        let segmentEnd = headerSize + 3 * relocSize + codeSize + readOnlySize + dataSize - bssSize
        guard segmentEnd <= size else { throw Issue.truncated }
        if relocSize > 0 {
            let table = try Self.read(file, at: headerSize, length: relocSize * 3, end: size)
            let count = stride(from: 0, to: table.count, by: 4).reduce(UInt64(0)) { sum, index in
                sum + Self.little(table[index..<(index + 4)])
            }
            guard count * 4 <= size - segmentEnd else { throw Issue.truncated }
        }
        containerVersion = UInt32(Self.little(header[8..<12]))
        isEncrypted = false
        status = .clearExecutable
    }

    private mutating func inspectCIA(_ file: ThreeDSImage) throws {
        let metadata: (titleID: UInt64, version: UInt16, hasEncryptedContent: Bool)
        do { metadata = try ThreeDSUpdateArchive.packageMetadata(file) }
        catch ThreeDSUpdateArchive.Issue.invalidArchive { throw Issue.invalidHeader }
        catch ThreeDSUpdateArchive.Issue.invalidContent { throw Issue.invalidContent }
        catch is ThreeDSUpdateArchive.Issue { throw Issue.invalidMetadata }
        titleID = Self.formattedTitleID(metadata.titleID)
        titleVersion = metadata.version
        isEncrypted = metadata.hasEncryptedContent
        switch metadata.titleID >> 32 {
        case 0x00040000, 0x00040002: status = .installableApplication
        case 0x0004000E, 0x0004008C: status = .updateOrAddOn
        default: status = .nonExecutable
        }
    }

    private static func formattedTitleID(_ id: UInt64) -> String? {
        id == 0 ? nil : String(format: "%016llX", id)
    }

    private static func read(_ file: ThreeDSImage, at offset: UInt64, length: UInt64, end: UInt64) throws -> Data {
        guard offset <= end, length <= end - offset else { throw Issue.truncated }
        return try file.read(at: offset, length: length)
    }

    private static func little(_ bytes: Data) -> UInt64 { bytes.reversed().reduce(0) { ($0 << 8) | UInt64($1) } }
}
