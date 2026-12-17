import CryptoKit
import Darwin
import Foundation
import ROMCatalog

enum CartridgePatchImport {
    static let extensions = ["ips", "ips32", "ups", "bps", "xdelta", "xdelta3", "vcdiff"]

    struct Prepared {
        let url: URL
        let receipt: CartridgePatchReceipt
    }

    static func prepare(source: Game, patch: URL, in directory: URL,
                        verifying expected: CartridgePatchChecksum? = nil) throws -> Prepared {
        try Task.checkCancellation()
        guard source.url.isFileURL, patch.isFileURL, directory.isFileURL,
              let maximumROMSize = maximumROMSize(for: source.platform) else {
            throw StudioError("请选择 GB、GBC、GBA 或 DS 游戏和本地补丁文件。")
        }
        let romExtension = source.url.pathExtension.lowercased()
        guard let extensionPlatform = ROMPlatform.fromExtension(romExtension),
              sameConsoleFamily(extensionPlatform, source.platform.romPlatform) else {
            throw StudioError("原游戏的文件扩展名与游戏平台不符。")
        }
        let patchExtension = patch.pathExtension.lowercased()
        let nativeFormat = CartridgePatch.Format(rawValue: patchExtension)
        guard extensions.contains(patchExtension) else {
            throw StudioError("请选择 IPS、IPS32、UPS、BPS 或 xdelta 补丁文件。")
        }

        let accessible = [source.url, patch].filter { $0.startAccessingSecurityScopedResource() }
        defer { accessible.forEach { $0.stopAccessingSecurityScopedResource() } }
        let original = try RegularFile(source.url.resolvingSymlinksInPath(), maximumSize: maximumROMSize)
        // Patch records and checksums can make a patch larger than the cartridge image.
        let instructions = try RegularFile(patch.resolvingSymlinksInPath(), maximumSize: 2 * maximumROMSize + 1024 * 1024)

        let files = FileManager.default
        let support = directory.deletingLastPathComponent().resolvingSymlinksInPath()
        let root = support.appendingPathComponent(directory.lastPathComponent, isDirectory: true)
        try createPrivateDirectory(support, withIntermediateDirectories: true)
        let gameDirectory = root.appendingPathComponent(source.id.uuidString, isDirectory: true)
        let stage = support.appendingPathComponent(".patch-\(UUID())", isDirectory: true)
        try createPrivateDirectory(stage, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: stage) }

        let output = stage.appendingPathComponent("Result", isDirectory: true)
        try createPrivateDirectory(output, withIntermediateDirectories: false)
        let baseName = safeStem(source.url, limit: 88, fallback: "游戏")
        let patchName = safeStem(patch, limit: 80, fallback: "补丁")
        let name = "\(baseName) [\(patchName)].\(romExtension)"
        let result = output.appendingPathComponent(name)

        let baseSHA256: String
        let patchSHA256: String
        let formatName: String
        if let nativeFormat {
            let base = try original.data()
            baseSHA256 = CartridgePatchChecksum.hex(SHA256.hash(data: base))
            try expected?.verify(sha256: baseSHA256) { try $0(base) }
            let patchData = try instructions.data()
            patchSHA256 = CartridgePatchChecksum.hex(SHA256.hash(data: patchData))
            let format: CartridgePatch.Format = nativeFormat == .ips && patchData.starts(with: "IPS32".utf8)
                ? .ips32 : nativeFormat
            formatName = format.rawValue.uppercased()
            let patched = try CartridgePatch.apply(patchData, format: format, to: base,
                                                   maximumOutputSize: maximumROMSize)
            try Task.checkCancellation()
            try patched.write(to: result, options: .withoutOverwriting)
        } else {
            // Give the external decoder private copies. The source and patch can be moved
            // after this point without changing the inputs or exposing a path replacement.
            let sourceCopy = stage.appendingPathComponent("Source.\(romExtension)")
            let patchCopy = stage.appendingPathComponent("Patch.\(patchExtension)")
            baseSHA256 = try original.copy(to: sourceCopy)
            if let expected {
                let snapshot = try RegularFile(sourceCopy, maximumSize: maximumROMSize)
                try expected.verify(sha256: baseSHA256, read: snapshot.read)
            }
            patchSHA256 = try instructions.copy(to: patchCopy)
            formatName = "xdelta"
            try CartridgeXDelta.apply(source: sourceCopy, patch: patchCopy, output: result,
                                      maximumOutputSize: maximumROMSize)
        }

        try Task.checkCancellation()
        let completed = try RegularFile(result, maximumSize: maximumROMSize)
        guard let inspection = ROMInspection.inspect(result), inspection.header == .valid,
              sameConsoleFamily(inspection.platform, source.platform.romPlatform) else {
            throw StudioError("补丁生成的游戏文件头无效。请核对补丁适用的游戏版本。")
        }
        let digest = try completed.digest()
        let resultSHA256 = CartridgePatchChecksum.hex(digest)
        let receipt = CartridgePatchReceipt(format: formatName, baseName: "\(baseName).\(romExtension)",
                                            patchName: "\(patchName).\(patchExtension)", baseSHA256: baseSHA256,
                                            patchSHA256: patchSHA256, resultSHA256: resultSHA256, expectedBase: expected)
        let key = resultSHA256.lowercased()
        let destination = gameDirectory.appendingPathComponent(key, isDirectory: true)
        try Task.checkCancellation()
        try createPrivateDirectory(root, withIntermediateDirectories: true)
        try createPrivateDirectory(gameDirectory, withIntermediateDirectories: true)
        if renamex_np(output.path, destination.path, UInt32(RENAME_EXCL)) == 0 {
            return Prepared(url: destination.appendingPathComponent(name).resolvingSymlinksInPath(), receipt: receipt)
        }
        guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

        // A concurrent import may have chosen a different display name for the same bytes.
        // Keep that name and verify the existing file before inserting it into the library.
        try requireDirectory(destination)
        let entries = try files.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles])
        guard entries.count == 1, let existing = entries.first, existing.pathExtension == romExtension,
              let saved = try? RegularFile(existing, maximumSize: maximumROMSize), saved.size == completed.size,
              try saved.digest() == digest else {
            throw StudioError("游戏补丁的本机副本已修改或损坏。")
        }
        return Prepared(url: existing.resolvingSymlinksInPath(), receipt: receipt)
    }

    private static func maximumROMSize(for platform: Platform) -> Int? {
        switch platform {
        case .gb, .gbc: 8 * 1024 * 1024
        case .gba: 32 * 1024 * 1024
        case .ds: 512 * 1024 * 1024
        case .threeDS, .switchConsole: nil
        }
    }

    private static func sameConsoleFamily(_ first: ROMPlatform, _ second: ROMPlatform) -> Bool {
        first == second || (first == .gb && second == .gbc) || (first == .gbc && second == .gb)
    }

    private static func createPrivateDirectory(_ url: URL, withIntermediateDirectories: Bool) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: withIntermediateDirectories,
                                                attributes: [.posixPermissions: 0o700])
        try requireDirectory(url)
    }

    private static func requireDirectory(_ url: URL) throws {
        var attributes = stat()
        guard lstat(url.path, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFDIR else {
            throw StudioError("无法使用游戏补丁的本机目录。")
        }
    }

    private static func safeStem(_ url: URL, limit: Int, fallback: String) -> String {
        var stem = ""
        var length = 0
        for character in url.deletingPathExtension().lastPathComponent {
            let clean = character.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0) || $0 == ":" || $0 == "/" || $0 == "\\"
            } ? "_" : String(character)
            let bytes = clean.decomposedStringWithCanonicalMapping.utf8.count
            guard length + bytes <= limit else { break }
            length += bytes
            stem += clean
        }
        stem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty || stem.hasPrefix(".") ? fallback : stem.precomposedStringWithCanonicalMapping
    }

    private struct RegularFile {
        private static let chunkSize = 1024 * 1024
        private let reader: FileHandle
        private let initial: stat

        var size: Int { Int(initial.st_size) }

        init(_ url: URL, maximumSize: Int) throws {
            let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { throw StudioError("无法读取「\(url.lastPathComponent)」。") }
            let reader = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var attributes = stat()
            guard fstat(descriptor, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
                  attributes.st_size > 0, attributes.st_size <= maximumSize else {
                throw StudioError("「\(url.lastPathComponent)」不是有效的文件，或超过了补丁工具支持的大小。")
            }
            self.reader = reader
            initial = attributes
        }

        func data() throws -> Data {
            var contents = Data(capacity: size)
            try read { contents.append($0) }
            return contents
        }

        func copy(to url: URL) throws -> String {
            let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let writer = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var hash = SHA256()
            try read {
                try writer.write(contentsOf: $0)
                hash.update(data: $0)
            }
            try writer.close()
            return CartridgePatchChecksum.hex(hash.finalize())
        }

        func digest() throws -> SHA256.Digest {
            var hash = SHA256()
            try read { hash.update(data: $0) }
            return hash.finalize()
        }

        func read(_ chunk: (Data) throws -> Void) throws {
            var remaining = size
            while remaining > 0 {
                try Task.checkCancellation()
                guard let bytes = try reader.read(upToCount: min(Self.chunkSize, remaining)), !bytes.isEmpty else {
                    throw StudioError("应用补丁时输入文件发生了变化。请重试。")
                }
                remaining -= bytes.count
                try chunk(bytes)
            }
            var current = stat()
            guard fstat(reader.fileDescriptor, &current) == 0, current.st_size == initial.st_size,
                  current.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec,
                  current.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec,
                  current.st_ctimespec.tv_sec == initial.st_ctimespec.tv_sec,
                  current.st_ctimespec.tv_nsec == initial.st_ctimespec.tv_nsec else {
                throw StudioError("应用补丁时输入文件发生了变化。请重试。")
            }
        }
    }
}
