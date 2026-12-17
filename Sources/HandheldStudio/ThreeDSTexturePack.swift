import CoreFoundation
import Darwin
import Foundation
import ImageIO
import ROMCatalog

struct ThreeDSTexturePack: Sendable {
    let titleID: String
    private let appDirectory: URL
    private let gameDirectoryParts: [String]

    private var textureParentParts: [String] { gameDirectoryParts + ["Azahar", "load", "textures"] }
    private var packParts: [String] { textureParentParts + [titleID] }

    init?(for game: Game, paths: StudioPaths) {
        guard game.platform == .threeDS,
              game.threeDSInstalledApplication != nil ||
                  ["3ds", "cci", "cxi", "app"].contains(game.url.pathExtension.lowercased()),
              let id = game.threeDSBaseTitleID else { return nil }
        titleID = String(format: "%016llX", id)
        let data = paths.data.standardizedFileURL
        appDirectory = data.deletingLastPathComponent().resolvingSymlinksInPath()
            .appending(path: data.lastPathComponent, directoryHint: .isDirectory)
        gameDirectoryParts = ["Saves", paths.gameDirectory(game).lastPathComponent]
    }

    var installedDirectory: URL? {
        guard let folder = try? checkedDirectory(packParts, create: false),
              let children = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
              children.contains(where: { $0 != ".DS_Store" }) else { return nil }
        return folder
    }

    func isUsable() -> Bool {
        guard let folder = try? checkedDirectory(packParts, create: false) else { return false }
        return (try? collectFiles(in: folder, installed: true)) != nil
    }

    func install(from source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let source = try sourceDirectory(source.standardizedFileURL)
        let files = try collectFiles(in: source, installed: false)
        guard let gameFolder = try checkedDirectory(gameDirectoryParts, create: true) else { throw Self.unsafePath }
        let access = try SaveProfileAccess(gameFolder)
        defer { withExtendedLifetime(access) {} }

        guard let parent = try checkedDirectory(textureParentParts, create: true) else { throw Self.unsafePath }
        let destination = parent.appending(path: titleID, directoryHint: .isDirectory)
        let manager = FileManager.default
        let stage = parent.appending(path: ".texture-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        try manager.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: stage) }

        for relativePath in files {
            let input = source.appending(path: relativePath)
            let output = stage.appending(path: relativePath)
            try manager.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: input, to: output)
        }
        _ = try collectFiles(in: stage, installed: true)
        let existing = try checkedDirectory(packParts, create: false)
        let operation = existing == nil ? RENAME_EXCL : RENAME_SWAP
        guard renamex_np(stage.path, destination.path, UInt32(operation)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func remove() throws {
        guard let gameFolder = try checkedDirectory(gameDirectoryParts, create: false) else { return }
        let access = try SaveProfileAccess(gameFolder)
        defer { withExtendedLifetime(access) {} }
        guard let folder = try checkedDirectory(packParts, create: false) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    private static var unsafePath: StudioError { StudioError("材质包目录包含符号链接或无法识别的文件。") }
    private static var invalidConfig: StudioError { StudioError("pack.json 的选项或纹理映射无效。") }
    private static var exceedsLimits: StudioError { StudioError("材质包的文件大小、数量或目录深度超出限制。") }
    private static let imageExtensions: Set<String> = ["png", "dds", "ktx"]
    private static let maxEntries = 65_536
    private static let maxImageBytes: UInt64 = 256 * 1_024 * 1_024
    private static let maxPackBytes: UInt64 = 16 * 1_024 * 1_024 * 1_024
    private static let maxConfigBytes: UInt64 = 4 * 1_024 * 1_024
    private static let legacyFilename = try? NSRegularExpression(
        pattern: #"^tex1_[0-9]+x[0-9]+_[0-9A-Fa-f]{1,16}_[0-9]+(?:_[^.]+)?(?:\.norm)?\.(?:png|dds|ktx)$"#
    )

    private func checkedDirectory(_ parts: [String], create: Bool) throws -> URL? {
        let manager = FileManager.default
        var current = appDirectory
        for component in [""] + parts {
            if !component.isEmpty { current = current.appending(path: component, directoryHint: .isDirectory) }
            switch try attributes(current)?[.type] as? FileAttributeType {
            case .typeDirectory: continue
            case nil:
                guard create else { return nil }
                try manager.createDirectory(at: current, withIntermediateDirectories: component.isEmpty)
            default: throw Self.unsafePath
            }
        }
        return current
    }

    private func sourceDirectory(_ source: URL) throws -> URL {
        guard source.isFileURL, try attributes(source)?[.type] as? FileAttributeType == .typeDirectory else {
            throw Self.unsafePath
        }
        // Accept a bare pack and the common extracted Azahar directory layouts.
        for parts in [["load", "textures", titleID], ["textures", titleID], [titleID]] {
            var candidate = source
            for part in parts {
                candidate = candidate.appending(path: part, directoryHint: .isDirectory)
                guard try attributes(candidate)?[.type] as? FileAttributeType == .typeDirectory else {
                    candidate = source
                    break
                }
            }
            if candidate != source { return candidate }
        }
        return source
    }

    private func attributes(_ url: URL) throws -> [FileAttributeKey: Any]? {
        do { return try FileManager.default.attributesOfItem(atPath: url.path) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func collectFiles(in root: URL, installed: Bool) throws -> [String] {
        let manager = FileManager.default
        let config = root.appending(path: "pack.json")
        let configAttributes = try attributes(config)
        let properties = try configAttributes.map { try packConfiguration(at: config, attributes: $0) }
        let mapped = properties?.names ?? []
        let skipMipmaps = properties?.skipMipmaps ?? true
        var files: [String] = configAttributes == nil ? [] : ["pack.json"]
        var size: UInt64 = (configAttributes?[.size] as? NSNumber)?.uint64Value ?? 0
        var entries = 0
        var replacements = 0

        func scan(_ folder: URL, prefix: String, depth: Int) throws {
            // Azahar scans up to 64 directory levels and opens replacement files on demand.
            guard depth < 64 else { throw Self.exceedsLimits }
            for name in try manager.contentsOfDirectory(atPath: folder.path) {
                entries += 1
                guard entries <= Self.maxEntries else { throw Self.exceedsLimits }
                let file = folder.appending(path: name)
                let relativePath = prefix + name
                let coreName = (name.hasSuffix(".") ? name.dropLast() : name[...])
                    .split(separator: ".", omittingEmptySubsequences: false)
                let info = try attributes(file)
                switch info?[.type] as? FileAttributeType {
                case .typeDirectory:
                    try scan(file, prefix: relativePath + "/", depth: depth + 1)
                case .typeRegular:
                    guard coreName.count <= 3, let suffix = coreName.last,
                          Self.imageExtensions.contains(String(suffix)) else { continue }
                    // Azahar treats a bare extension as a texture, then underflows its filename parser.
                    if coreName.count == 1 {
                        if installed { throw Self.unsafePath }
                        continue
                    }
                    if name.hasPrefix("._"), !mapped.contains(name) { continue }
                    guard let length = (info?[.size] as? NSNumber)?.uint64Value,
                          length > 0, length <= Self.maxImageBytes else { throw Self.exceedsLimits }
                    guard try Self.hasTextureData(file, suffix: suffix, length: length) else {
                        throw StudioError("材质包里的文件 \(name) 已损坏或格式不受支持。")
                    }
                    size += length
                    guard size <= Self.maxPackBytes else { throw Self.exceedsLimits }
                    files.append(relativePath)
                    if (!skipMipmaps || suffix != "dds"),
                       mapped.contains(name) || Self.legacyFilename?.firstMatch(
                           in: name, range: NSRange(name.startIndex..., in: name)) != nil {
                        replacements += 1
                    }
                default: throw Self.unsafePath
                }
            }
        }

        try scan(root, prefix: "", depth: 0)
        guard replacements > 0 else {
            throw StudioError("这个目录里没有 Azahar 可以识别的替换材质。请选择包含 tex1_ 文件或 pack.json 映射的材质包。")
        }
        return files
    }

    private static func hasTextureData(_ file: URL, suffix: Substring, length: UInt64) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let header = Array(try handle.read(upToCount: 148) ?? Data())
        func number(at offset: Int, bigEndian: Bool = false) -> UInt32 {
            let bytes = header[offset..<offset + 4]
            return bigEndian
                ? bytes.reduce(0) { ($0 << 8) | UInt32($1) }
                : bytes.reversed().reduce(0) { ($0 << 8) | UInt32($1) }
        }
        func dimensionsAreValid(_ width: UInt32, _ height: UInt32) -> Bool {
            width > 0 && width <= 16_384 && height > 0 && height <= 16_384 &&
                UInt64(width) * UInt64(height) <= 64 * 1_024 * 1_024
        }

        switch suffix {
        case "png":
            guard length >= 57, header.count >= 33,
                  header.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
                  number(at: 8, bigEndian: true) == 13, header[12..<16].elementsEqual("IHDR".utf8),
                  dimensionsAreValid(number(at: 16, bigEndian: true), number(at: 20, bigEndian: true)) else { return false }
            try handle.seek(toOffset: length - 12)
            let end = try handle.read(upToCount: 12)
            guard end == Data([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]),
                  let image = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(image) > 0 else { return false }
            return CGImageSourceGetStatusAtIndex(image, 0) == .statusComplete
        case "dds":
            guard length > 128, header.count >= 128, header.starts(with: "DDS ".utf8),
                  number(at: 4) == 124, number(at: 76) == 32,
                  dimensionsAreValid(number(at: 16), number(at: 12)) else { return false }
            let hasExtendedHeader = header[84..<88].elementsEqual("DX10".utf8)
            return length > (hasExtendedHeader ? 148 : 128)
        case "ktx":
            guard length > 68, header.count >= 64,
                  header.starts(with: [171, 75, 84, 88, 32, 49, 49, 187, 13, 10, 26, 10]),
                  number(at: 12) == 0x04030201,
                  dimensionsAreValid(number(at: 36), number(at: 40)) else { return false }
            let imageSizeOffset = 64 + UInt64(number(at: 60))
            guard imageSizeOffset + 4 < length else { return false }
            try handle.seek(toOffset: imageSizeOffset)
            guard let sizeBytes = try handle.read(upToCount: 4), sizeBytes.count == 4 else { return false }
            let imageSize = sizeBytes.reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            return imageSize > 0 && imageSizeOffset + 4 + imageSize <= length
        default: return false
        }
    }

    private func packConfiguration(at file: URL, attributes: [FileAttributeKey: Any]) throws
        -> (names: Set<String>, skipMipmaps: Bool) {
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let length = (attributes[.size] as? NSNumber)?.uint64Value,
              length > 0, length <= Self.maxConfigBytes,
              let bytes = try? Data(contentsOf: file),
              String(data: bytes, encoding: .utf8) != nil,
              let unpacked = Self.withoutJSONComments(bytes),
              let json = try? JSONSerialization.jsonObject(with: unpacked) as? [String: Any],
              let options = json["options"] as? [String: Any] else { throw Self.invalidConfig }
        for key in ["skip_mipmap", "flip_png_files", "use_new_hash"] {
            guard let value = options[key] as? NSNumber,
                  CFGetTypeID(value) == CFBooleanGetTypeID() else { throw Self.invalidConfig }
        }
        let skipMipmaps = (options["skip_mipmap"] as? NSNumber)?.boolValue ?? true
        guard let rawMapping = json["textures"], !(rawMapping is NSNull) else { return ([], skipMipmaps) }
        guard let mapping = rawMapping as? [String: Any] else { throw Self.invalidConfig }
        var names = Set<String>()
        for (key, value) in mapping {
            let hex = key.lowercased().hasPrefix("0x") ? key.dropFirst(2) : key[...]
            guard !hex.isEmpty, hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                  UInt64(hex, radix: 16) != nil else { throw Self.invalidConfig }
            let references: [String]
            if let name = value as? String { references = [name] }
            else if let list = value as? [String] { references = list }
            else { throw Self.invalidConfig }
            for path in references {
                let parts = path.split(separator: "/", omittingEmptySubsequences: false)
                guard let name = parts.last, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                      !path.contains("\\"), !path.contains("\0") else { throw Self.invalidConfig }
                names.insert(String(name))
            }
        }
        return (names, skipMipmaps)
    }

    // Azahar accepts C-style comments and rejects trailing commas. Foundation differs on both.
    private static func withoutJSONComments(_ data: Data) -> Data? {
        var bytes = Array(data)
        var index = 0
        var quoted = false
        var lastToken: UInt8?
        while index < bytes.count {
            switch bytes[index] {
            case 34: quoted.toggle()
            case 92 where quoted: index += 1
            case 47 where !quoted && index + 1 < bytes.count:
                if bytes[index + 1] == 47 {
                    while index < bytes.count, bytes[index] != 10, bytes[index] != 13 {
                        bytes[index] = 32
                        index += 1
                    }
                    continue
                }
                if bytes[index + 1] == 42 {
                    bytes[index] = 32
                    bytes[index + 1] = 32
                    index += 2
                    while index + 1 < bytes.count, bytes[index] != 42 || bytes[index + 1] != 47 {
                        bytes[index] = 32
                        index += 1
                    }
                    guard index + 1 < bytes.count else { return nil }
                    bytes[index] = 32
                    bytes[index + 1] = 32
                    index += 1
                }
            case 93, 125:
                if !quoted, lastToken == 44 { return nil }
            default: break
            }
            if !quoted, bytes[index] != 9, bytes[index] != 10, bytes[index] != 13, bytes[index] != 32 {
                lastToken = bytes[index]
            }
            index += 1
        }
        return Data(bytes)
    }
}
