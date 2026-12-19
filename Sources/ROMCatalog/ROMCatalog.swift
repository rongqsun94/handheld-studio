import CryptoKit
import Darwin
import Foundation

public enum ROMPlatform: String, Codable, Sendable {
    case gb, gbc, gba, nds
    case threeDS = "3ds"
    case switchConsole = "switch"

    public static func fromExtension(_ fileExtension: String) -> Self? {
        let suffix = fileExtension.lowercased()
        if ThreeDSFile.extensions.contains(suffix) { return .threeDS }
        return switch suffix {
        case "gb": .gb
        case "gbc": .gbc
        case "gba": .gba
        case "nds": .nds
        case "nca", "nro", "nso", "nsp", "xci": .switchConsole
        default: nil
        }
    }

    /// Infers the platform of a classic file without validating or hashing the cartridge.
    public static func detectClassic(at url: URL) -> Self? {
        guard let platform = fromExtension(url.pathExtension) else { return nil }
        switch platform {
        case .gb:
            guard let (file, _) = openRegularROMFile(url) else { return .gb }
            defer { try? file.close() }
            do {
                try file.seek(toOffset: UInt64(gameBoyColorFlagOffset))
                return Self.gb.gameBoyPlatform(colorFlag: try file.read(upToCount: 1)?.first)
            } catch {
                return .gb
            }
        case .gbc, .gba, .nds: return platform
        case .threeDS, .switchConsole: return nil
        }
    }

    fileprivate static let gameBoyColorFlagOffset = 0x143

    fileprivate func gameBoyPlatform(colorFlag: UInt8?) -> Self {
        colorFlag == 0x80 || colorFlag == 0xc0 ? .gbc : self
    }

    public var coreName: String? {
        switch self {
        case .gb, .gbc, .gba: "mgba_libretro.dylib"
        case .nds: "melondsds_libretro.dylib"
        case .threeDS: "azahar_libretro.dylib"
        case .switchConsole: nil
        }
    }

    public var optionalCoreName: String? {
        switch self {
        case .gb, .gbc, .gba: "mgba_cheats_libretro.dylib"
        case .threeDS: "azahar_states_libretro.dylib"
        case .nds: Self.dsClockCore
        case .switchConsole: nil
        }
    }

    public var enhancedCoreNames: [String] {
        let legacy = optionalCoreName.map { [$0] } ?? []
        return self == .threeDS ? [Self.azaharUnifiedCore] + legacy : legacy
    }

    public static let dsClockCore = "melondsds_clock_libretro.dylib"
    public static let dsUnifiedCore = "melondsds_unified_libretro.dylib"
    public static let azaharUnifiedCore = "azahar_vulkan_libretro.dylib"

    public static var coreArchitecture: String {
        #if arch(arm64)
        "arm64"
        #else
        "x86_64"
        #endif
    }
}

public struct CartridgeIdentity: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case sha1, cartCode, titleId
    }

    public let kind: Kind
    public let value: String
}

public struct ROMInspection: Codable, Sendable {
    public enum Header: String, Codable, Sendable {
        case valid
        case invalid
        case unreadable
        case installedByEngine
        case readByEngine
    }

    public let platform: ROMPlatform
    public let header: Header
    public let identity: CartridgeIdentity?
    public let switchContainer: SwitchContainerInspection?
    public let cartridgeSHA1: String?

    private init(_ platform: ROMPlatform, _ header: Header, _ identity: CartridgeIdentity? = nil,
                 switchContainer: SwitchContainerInspection? = nil, cartridgeSHA1: String? = nil) {
        self.platform = platform
        self.header = header
        self.identity = identity
        self.switchContainer = switchContainer
        self.cartridgeSHA1 = cartridgeSHA1
    }

    public static func inspect(_ url: URL, switchGame: SwitchGameIdentification? = nil,
                               includeCartridgeSHA1: Bool = false) -> ROMInspection? {
        let fileExtension = url.pathExtension.lowercased()
        guard let platform = ROMPlatform.fromExtension(fileExtension) else { return nil }
        if let container = SwitchContainerInspection.inspect(url) {
            let header: Header = switch container.issue {
            case nil, .tableTooLarge: .readByEngine
            case .unreadable: .unreadable
            default: .invalid
            }
            let identity = container.issue == nil && switchGame?.status == .baseGame
                ? switchGame?.titleID.map { CartridgeIdentity(kind: .titleId, value: $0) }
                : nil
            return ROMInspection(platform, header, identity, switchContainer: container)
        }
        guard let (file, original) = openRegularROMFile(url) else { return ROMInspection(platform, .unreadable) }
        defer { try? file.close() }
        guard let size = Int(exactly: original.st_size), size >= 0 else {
            return ROMInspection(platform, .unreadable)
        }
        do {
            let prefix = [UInt8](try file.read(upToCount: 0x200) ?? Data())
            switch platform {
            case .gb, .gbc:
                let offset = ROMPlatform.gameBoyColorFlagOffset
                let colorFlag = prefix.indices.contains(offset) ? prefix[offset] : nil
                let gameBoy = platform.gameBoyPlatform(colorFlag: colorFlag)
                guard prefix.count >= 0x150, size <= 8 * 1024 * 1024 else {
                    return ROMInspection(gameBoy, .invalid)
                }
                let checksum = prefix[0x134...0x14c].reduce(UInt8(0)) { $0 &- $1 &- 1 }
                guard prefix[0x14d] == checksum else { return ROMInspection(gameBoy, .invalid) }
                guard let digest = try cartridgeHash(file, length: size, original: original) else {
                    return ROMInspection(gameBoy, .unreadable)
                }
                return ROMInspection(gameBoy, .valid, CartridgeIdentity(kind: .sha1, value: digest))
            case .gba:
                guard prefix.count >= 0xc0, prefix[0xb2] == 0x96,
                      prefix[0xa0...0xbc].reduce(UInt8(0) &- 0x19, { $0 &- $1 }) == prefix[0xbd] else {
                    return ROMInspection(platform, .invalid)
                }
                let hash = includeCartridgeSHA1 && size <= 32 * 1024 * 1024
                    ? try cartridgeHash(file, length: size, original: original) : nil
                return ROMInspection(platform, .valid, cartCode(prefix[0xac...0xaf]), cartridgeSHA1: hash)
            case .nds:
                guard prefix.count >= 0x160 else { return ROMInspection(platform, .invalid) }
                let checksum = prefix[..<0x15e].reduce(UInt16.max) { crc, byte in
                    (0..<8).reduce(crc ^ UInt16(byte)) { crc, _ in
                        (crc >> 1) ^ (crc & 1 == 1 ? 0xa001 : 0)
                    }
                }
                guard checksum == UInt16(prefix[0x15e]) | UInt16(prefix[0x15f]) << 8 else {
                    return ROMInspection(platform, .invalid)
                }
                let hash = includeCartridgeSHA1 && size <= 512 * 1024 * 1024
                    ? try cartridgeHash(file, length: size, original: original) : nil
                return ROMInspection(platform, .valid, cartCode(prefix[0x0c...0x0f]), cartridgeSHA1: hash)
            case .threeDS:
                return try inspect3DS(prefix, file: file, size: size, url: url, fileExtension: fileExtension)
            case .switchConsole:
                switch fileExtension {
                case "nro": return ROMInspection(platform, hasMagic("NRO0", in: prefix, at: 0x10) ? .valid : .invalid)
                case "nso": return ROMInspection(platform, hasMagic("NSO0", in: prefix) ? .valid : .invalid)
                default: return ROMInspection(platform, .readByEngine)
                }
            }
        } catch {
            return ROMInspection(platform, .unreadable)
        }
    }

    private static func cartridgeHash(_ file: FileHandle, length: Int, original: stat) throws -> String? {
        try file.seek(toOffset: 0)
        var hash = Insecure.SHA1()
        var remaining = length
        while remaining > 0 {
            guard let bytes = try file.read(upToCount: min(remaining, 256 * 1024)), !bytes.isEmpty else { return nil }
            hash.update(data: bytes)
            remaining -= bytes.count
        }
        var current = stat()
        guard fstat(file.fileDescriptor, &current) == 0, current.st_size == original.st_size,
              current.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec,
              current.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec,
              current.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec,
              current.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec else { return nil }
        return hash.finalize().map { String(format: "%02X", $0) }.joined()
    }

    private static func inspect3DS(
        _ prefix: [UInt8], file: FileHandle, size: Int, url: URL, fileExtension: String
    ) throws -> ROMInspection {
        if ThreeDSFile.compressedExtensions.contains(fileExtension) || hasMagic("Z3DS", in: prefix) {
            guard let game = ThreeDSGameInspection.inspect(url), game.status != .invalid else {
                return ROMInspection(.threeDS, .invalid)
            }
            if game.format == .cia { return ROMInspection(.threeDS, .installedByEngine) }
            return ROMInspection(.threeDS, .valid,
                                 game.titleID.map { CartridgeIdentity(kind: .titleId, value: $0) })
        }
        if fileExtension == "3dsx" {
            return ROMInspection(.threeDS, hasMagic("3DSX", in: prefix) ? .valid : .invalid)
        }
        if fileExtension == "cia" { return ROMInspection(.threeDS, .installedByEngine) }
        if ["bcxi", "bcci"].contains(fileExtension) { return ROMInspection(.threeDS, .readByEngine) }

        var content = prefix
        if hasMagic("NCSD", in: prefix, at: 0x100) {
            guard prefix.count >= 0x128 else { return ROMInspection(.threeDS, .invalid) }
            let offset = readLittleEndian(prefix[0x120..<0x124]) * 0x200
            let length = readLittleEndian(prefix[0x124..<0x128]) * 0x200
            guard offset >= 0x200, length >= 0x200, offset + length <= UInt64(size) else {
                return ROMInspection(.threeDS, .invalid)
            }
            try file.seek(toOffset: offset)
            content = [UInt8](try file.read(upToCount: 0x200) ?? Data())
        }
        guard content.count >= 0x120, hasMagic("NCCH", in: content, at: 0x100) else {
            return ROMInspection(.threeDS, .invalid)
        }
        let program = readLittleEndian(content[0x118..<0x120])
        let identity = program == 0 ? nil : CartridgeIdentity(kind: .titleId, value: String(format: "%016llX", program))
        return ROMInspection(.threeDS, .valid, identity)
    }

    private static func cartCode(_ bytes: ArraySlice<UInt8>) -> CartridgeIdentity? {
        guard bytes.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }),
              let code = String(bytes: bytes, encoding: .ascii) else { return nil }
        return CartridgeIdentity(kind: .cartCode, value: code)
    }

    private static func readLittleEndian(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        bytes.reversed().reduce(0) { ($0 << 8) | UInt64($1) }
    }

    private static func hasMagic(_ magic: String, in bytes: [UInt8], at offset: Int = 0) -> Bool {
        let magicBytes = magic.utf8
        guard bytes.count >= offset + magicBytes.count else { return false }
        return bytes[offset..<(offset + magicBytes.count)].elementsEqual(magicBytes)
    }
}

private func openRegularROMFile(_ url: URL) -> (FileHandle, stat)? {
    guard url.isFileURL else { return nil }
    let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    var metadata = stat()
    guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else {
        _ = close(descriptor)
        return nil
    }
    return (FileHandle(fileDescriptor: descriptor, closeOnDealloc: true), metadata)
}

public struct PokemonCatalog: Decodable, Sendable {
    public struct Title: Codable, Sendable {
        public struct Identifier: Codable, Sendable {
            public let kind: CartridgeIdentity.Kind
            public let value: String
            public let region: String
            public let source: String
        }

        public let id: String
        public let name: String
        public let generation: Int
        public let platform: ROMPlatform
        public let identifiers: [Identifier]
    }

    public struct Match: Sendable {
        public let title: Title
        public let identifier: Title.Identifier
    }

    public let schemaVersion: Int
    public let titles: [Title]

    public static func load(at url: URL) throws -> Self {
        let catalog = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard catalog.schemaVersion == 1 else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url])
        }
        return catalog
    }

    public static func defaultURL() -> URL? {
        let executableDirectory = Bundle.main.executableURL?.deletingLastPathComponent()
        let folders = [
            Bundle.main.resourceURL,
            executableDirectory?.deletingLastPathComponent().appendingPathComponent("Resources"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources")
        ]
        return folders.compactMap { $0?.appendingPathComponent("PokemonCatalog.json") }
            .first { FileManager.default.isReadableFile(atPath: $0.path) }
    }

    public func match(_ inspection: ROMInspection) -> Match? {
        let identities = [inspection.cartridgeSHA1.map { CartridgeIdentity(kind: .sha1, value: $0) },
                          inspection.identity].compactMap { $0 }
        let gameBoyPlatforms: Set<ROMPlatform> = [.gb, .gbc]
        for identity in identities {
            for title in titles where title.platform == inspection.platform
                || (identity.kind == .sha1 && gameBoyPlatforms.contains(title.platform)
                    && gameBoyPlatforms.contains(inspection.platform)) {
                if let identifier = title.identifiers.first(where: {
                    $0.kind == identity.kind && $0.value.caseInsensitiveCompare(identity.value) == .orderedSame
                }) {
                    return Match(title: title, identifier: identifier)
                }
            }
        }
        return nil
    }
}
