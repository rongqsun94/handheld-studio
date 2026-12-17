import CryptoKit
import Darwin
import Foundation
import ROMCatalog

public struct ThreeDSUpdateStore: Sendable {
    public struct Version: Equatable, Identifiable, Sendable {
        public enum Source: Sendable { case installed, package, backup }

        public let id: String
        public let version: UInt16?
        public let fingerprint: String?
        public let source: Source

        public var label: String {
            if let version { return "版本 \(version)" }
            return source == .backup ? "未识别版本的备份" : "已安装更新"
        }
    }

    public struct Status: Sendable {
        public let active: Version?
        public let available: [Version]
        public var hasActiveContent: Bool { active != nil }
    }

    public let sdCard: URL
    public let baseTitleID: UInt64
    private var updateTitleID: UInt64 { 0x0004000E00000000 | (baseTitleID & 0xFFFFFFFF) }
    private var titleFolder: String { String(format: "%08llx", baseTitleID & 0xFFFFFFFF) }

    public init(sdCard: URL, baseTitleID: UInt64) {
        self.sdCard = sdCard.resolvingSymlinksInPath().standardizedFileURL
        self.baseTitleID = baseTitleID
    }

    public func status() throws -> Status {
        Status(active: try activeVersion(), available: try storedVersions())
    }

    public func activeVersion() throws -> Version? {
        let live = try activeContent()
        return try fileType(live) == nil ? nil : currentVersion(in: live)
    }

    /// Copies the installed update into an isolated Azahar profile, or switches that profile to the base game.
    @discardableResult
    public func synchronizeActiveUpdate(to destination: Self) throws -> Version? {
        guard baseTitleID == destination.baseTitleID else { throw Issue.wrongTitle }
        if sdCard.path == destination.sdCard.path { return try activeVersion() }

        return try withExistingReadLock {
            let source = try activeContent()
            guard try fileType(source) != nil, let version = try currentVersion(in: source) else {
                if try destination.activeVersion() != nil { try destination.disable() }
                return nil
            }
            try validateTree(at: source)
            return try destination.withWriteLock { library in
                try destination.replaceActive(with: source, library: library, expectedVersion: version)
                return try destination.activeVersion()
            }
        }
    }

    @discardableResult
    public func install(_ archive: ThreeDSUpdateArchive) throws -> Status {
        guard archive.baseTitleID == baseTitleID, archive.updateTitleID == updateTitleID else {
            throw Issue.wrongTitle
        }
        return try withWriteLock { library in
            let staged = library.appending(path: ".import-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: staged) }
            try archive.extract(to: staged)
            let metadata = try ThreeDSUpdateArchive.installedMetadata(
                staged.appending(path: "00000000.tmd"), updateTitleID: updateTitleID)
            guard archive.version == metadata.version else { throw Issue.changedVersion }
            let cached = library.appending(path: "package-\(metadata.fingerprint)", directoryHint: .isDirectory)
            if let type = try fileType(cached) {
                guard type == .typeDirectory else { throw Issue.unsafeLayout }
                try validateTree(at: cached)
                if !FileManager.default.contentsEqual(atPath: cached.path, andPath: staged.path) {
                    try rename(staged, to: cached, flags: UInt32(RENAME_SWAP))
                }
            } else {
                try rename(staged, to: cached, flags: UInt32(RENAME_EXCL))
            }
            try replaceActive(with: cached, library: library)
            return try status()
        }
    }

    @discardableResult
    public func activate(_ version: Version) throws -> Status {
        try withWriteLock { library in
            guard try storedVersions().contains(version) else { throw Issue.changedVersion }
            let saved = library.appending(path: version.id, directoryHint: .isDirectory)
            try validateTree(at: saved)
            try replaceActive(with: saved, library: library)
            return try status()
        }
    }

    @discardableResult
    public func disable() throws -> Status {
        try withWriteLock { library in
            let live = try activeContent()
            guard try fileType(live) != nil, let current = try currentVersion(in: live) else { return try status() }
            try saveCurrent(live, current: current, library: library)
            let retired = live.deletingLastPathComponent().appending(path: ".old-update-\(UUID().uuidString)")
            try rename(live, to: retired, flags: UInt32(RENAME_EXCL))
            try? FileManager.default.removeItem(at: retired)
            return try status()
        }
    }

    private func replaceActive(with saved: URL, library: URL, expectedVersion: Version? = nil) throws {
        let live = try activeContent(createParents: true)
        let existing = try fileType(live) != nil
        if existing, let current = try currentVersion(in: live) {
            try validateTree(at: live)
            if FileManager.default.contentsEqual(atPath: live.path, andPath: saved.path) { return }
            try saveCurrent(live, current: current, library: library)
        }
        let staged = live.deletingLastPathComponent().appending(path: ".new-update-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staged) }
        try copyDirectory(saved, to: staged)
        if let expectedVersion {
            try validateTree(at: staged)
            guard try currentVersion(in: staged) == expectedVersion else { throw Issue.changedVersion }
        }
        try rename(staged, to: live, flags: existing ? UInt32(RENAME_SWAP) : UInt32(RENAME_EXCL))
    }

    private func saveCurrent(_ live: URL, current: Version, library: URL) throws {
        try validateTree(at: live)
        for version in try storedVersions() where version.fingerprint == current.fingerprint {
            let candidate = library.appending(path: version.id, directoryHint: .isDirectory)
            try validateTree(at: candidate)
            if FileManager.default.contentsEqual(atPath: live.path, andPath: candidate.path) { return }
        }
        let id = UUID().uuidString.lowercased()
        let stage = library.appending(path: ".backup-\(id)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: stage) }
        try copyDirectory(live, to: stage)
        let backup = library.appending(path: "backup-\(id)", directoryHint: .isDirectory)
        try rename(stage, to: backup, flags: UInt32(RENAME_EXCL))
    }

    private func currentVersion(in content: URL) throws -> Version? {
        let files = try contents(of: content)
        guard !files.isEmpty else { return nil }
        return try describe(content, entries: files, id: "active", source: .installed)
    }

    private func storedVersions() throws -> [Version] {
        let library = try updateLibrary()
        guard try fileType(library) != nil else { return [] }
        return try contents(of: library).compactMap { folder in
            let id = folder.lastPathComponent
            let source: Version.Source
            if id.hasPrefix("package-"), isLowerHex(String(id.dropFirst(8)), length: 64) {
                source = .package
            } else if id.hasPrefix("backup-"), UUID(uuidString: String(id.dropFirst(7))) != nil {
                source = .backup
            } else { return nil }
            guard try fileType(folder) == .typeDirectory else { return nil }
            let files = try contents(of: folder)
            let result = try describe(folder, entries: files, id: id, source: source)
            if source == .package && result.fingerprint != String(id.dropFirst(8)) {
                return nil
            }
            return result
        }.sorted {
            if $0.version != $1.version { return ($0.version ?? 0) > ($1.version ?? 0) }
            return $0.id < $1.id
        }
    }

    private func describe(_ directory: URL, entries: [URL], id: String, source: Version.Source) throws -> Version {
        // Native Azahar uses the smallest installed TMD ID when loading content.
        let metadata = entries.filter {
            $0.pathExtension == "tmd" && isLowerHex($0.deletingPathExtension().lastPathComponent, length: 8)
        }.min(by: { $0.lastPathComponent < $1.lastPathComponent })
        if let metadata, try fileType(metadata) == .typeRegular,
           let content = try? ThreeDSUpdateArchive.installedMetadata(metadata, updateTitleID: updateTitleID) {
            let main = directory.appending(path: content.mainRelativePath)
            if !content.mainRelativePath.contains("/") || (try? fileType(main.deletingLastPathComponent())) == .typeDirectory,
               try fileType(main) == .typeRegular,
               let size = try main.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               size >= 0, UInt64(size) == content.mainSize {
                return Version(id: id, version: content.version, fingerprint: content.fingerprint, source: source)
            }
        }
        if metadata == nil {
            let fallback = directory.appending(path: "00000000.app")
            if try fileType(fallback) == .typeRegular {
                // Older hand-installed updates may use Azahar's default content ID without a TMD.
                return Version(id: id, version: nil, fingerprint: "legacy-\(try digest(fallback))", source: source)
            }
        }
        return Version(id: id, version: nil, fingerprint: nil, source: source)
    }

    private func digest(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let buffer = try file.read(upToCount: 1_048_576), !buffer.isEmpty { hash.update(data: buffer) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func activeContent(createParents: Bool = false) throws -> URL {
        let zeroID = String(repeating: "0", count: 32)
        let directories = ["Nintendo 3DS", zeroID, zeroID, "title", "0004000e", titleFolder]
        let parent = try directory(list: directories, create: createParents)
        let content = parent.appending(path: "content", directoryHint: .isDirectory)
        if let type = try fileType(content), type != .typeDirectory { throw Issue.unsafeLayout }
        return content
    }

    private func updateLibrary(create: Bool = false) throws -> URL {
        try directory(list: [".handheld-studio-3ds-updates", titleFolder], create: create)
    }

    private func directory(list: [String], create: Bool) throws -> URL {
        guard sdCard.isFileURL, baseTitleID >> 32 == 0x00040000 else { throw Issue.wrongTitle }
        if let type = try fileType(sdCard), type != .typeDirectory { throw Issue.unsafeLayout }
        let manager = FileManager.default
        if create { try manager.createDirectory(at: sdCard, withIntermediateDirectories: true) }
        var url = sdCard
        for name in list {
            url.append(path: name, directoryHint: .isDirectory)
            if let type = try fileType(url) {
                guard type == .typeDirectory else { throw Issue.unsafeLayout }
            } else if create {
                // Multiple Studio processes can create the same store before they take its lock.
                try manager.createDirectory(at: url, withIntermediateDirectories: true)
                guard try fileType(url) == .typeDirectory else { throw Issue.unsafeLayout }
            }
        }
        return url
    }

    private func withWriteLock<T>(_ operation: (URL) throws -> T) throws -> T {
        let library = try updateLibrary(create: true)
        let path = library.appending(path: ".lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw posixError() }
        return try withLock(fd, mode: LOCK_EX) { try operation(library) }
    }

    private func withExistingReadLock<T>(_ operation: () throws -> T) throws -> T {
        // Updates installed by native Azahar may not have a Studio lock file.
        let path = try updateLibrary().appending(path: ".lock").path
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return try operation() }
        guard fd >= 0 else { throw posixError() }
        return try withLock(fd, mode: LOCK_SH, operation)
    }

    private func withLock<T>(_ fd: Int32, mode: Int32, _ operation: () throws -> T) throws -> T {
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Issue.unsafeLayout }
        guard flock(fd, mode | LOCK_NB) == 0 else { throw Issue.busy }
        return try operation()
    }

    private func validateTree(at directory: URL) throws {
        for url in try contents(of: directory) {
            switch try fileType(url) {
            case .typeRegular: continue
            case .typeDirectory:
                // Native content only nests one optional-content directory.
                guard url.lastPathComponent == "00000000",
                      try contents(of: url).allSatisfy({ try fileType($0) == .typeRegular }) else {
                    throw Issue.unsafeLayout
                }
            default: throw Issue.unsafeLayout
            }
        }
    }

    private func contents(of directory: URL) throws -> [URL] {
        guard try fileType(directory) == .typeDirectory else { throw Issue.unsafeLayout }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }

    private func fileType(_ url: URL) throws -> FileAttributeType? {
        do { return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return nil }
    }

    private func isLowerHex(_ text: String, length: Int) -> Bool {
        text.utf8.count == length && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private func copyDirectory(_ input: URL, to output: URL) throws {
        if clonefile(input.path, output.path, 0) != 0 {
            try FileManager.default.copyItem(at: input, to: output)
        }
    }

    private func rename(_ input: URL, to output: URL, flags: UInt32) throws {
        if renamex_np(input.path, output.path, flags) != 0 { throw posixError() }
    }

    private func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    private enum Issue: LocalizedError {
        case wrongTitle, unsafeLayout, changedVersion, busy

        var errorDescription: String? {
            switch self {
            case .wrongTitle: "这个更新包与游戏本体的 Title ID 不匹配。"
            case .unsafeLayout: "3DS 更新目录含有无法识别的文件或链接。"
            case .changedVersion: "缓存的更新内容已变化。请重新检查游戏更新。"
            case .busy: "此游戏的更新配置正在写入。"
            }
        }
    }
}
