import CoreFoundation
import Darwin
import Foundation

struct SwitchDLCItem: Hashable, Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let archive: URL
        let ncaPath: String
    }

    let archive: URL
    let titleID: UInt64
    let ncaPath: String
    var enabled: Bool

    var id: ID { ID(archive: archive, ncaPath: ncaPath) }
    var title: String { String(format: "%016llX", titleID) }
}

struct RyubingDLCStore: Sendable {
    let titleID: UInt64
    let folder: URL
    var document: URL { folder.appending(path: "dlc.json") }

    private static let maximumSize = 4 * 1024 * 1024

    init?(profile: URL, titleID: String) {
        guard let title = SwitchTitleID.normalize(titleID), let number = UInt64(title, radix: 16),
              number & ~0x1FFF != 0 else { return nil }
        self.titleID = number & ~0x1FFF
        let nativeID = String(format: "%016llx", self.titleID)
        folder = profile.resolvingSymlinksInPath().appending(path: "games/\(nativeID)", directoryHint: .isDirectory)
    }

    func load() throws -> [SwitchDLCItem] {
        try read().flatMap { $0.rows.map(\.item) }
    }

    func save(_ entries: [SwitchDLCItem], previous: [SwitchDLCItem]) throws {
        try validateLocation()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let lockPath = folder.appending(path: ".studio-dlc.lock")
        let descriptor = open(lockPath.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var lockInfo = stat()
        guard fstat(descriptor, &lockInfo) == 0, lockInfo.st_mode & S_IFMT == S_IFREG,
              flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw StudioError("此游戏的附加内容设置正在保存。")
        }

        let source = try read()
        guard source.flatMap({ $0.rows.map(\.item) }) == previous else {
            throw StudioError("Ryubing 的附加内容设置已变化。请关闭窗口后重新打开。")
        }
        try validate(entries, previous: previous)
        let changed = Self.updated(source, to: entries)
        let result = try JSONSerialization.data(withJSONObject: changed,
                                                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        guard result.count <= Self.maximumSize else { throw Self.unreadable }
        try result.write(to: document, options: .atomic)
    }

    private func validate(_ entries: [SwitchDLCItem], previous: [SwitchDLCItem]) throws {
        guard Set(entries.map(\.id)).count == entries.count else {
            throw StudioError("同一个附加内容文件已登记。")
        }
        let existing = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
        let enabledIDs = Dictionary(grouping: entries.filter(\.enabled), by: \.titleID)
        for item in entries {
            guard belongsToGame(item.titleID), Self.validNCA(item.ncaPath), item.archive.isFileURL,
                  item.archive.path.hasPrefix("/"), !item.archive.path.utf8.contains(0) else {
                throw StudioError("附加内容与当前游戏不匹配。")
            }
            if let before = existing[item.id] {
                guard before.titleID == item.titleID else {
                    throw StudioError("附加内容的 Title ID 已变化。请移除旧登记后重新添加。")
                }
                if before.enabled == item.enabled { continue }
            }

            guard item.enabled || existing[item.id] == nil else { continue }
            guard ["nsp", "xci"].contains(item.archive.pathExtension) else {
                throw StudioError("请使用扩展名为小写 .nsp 或 .xci 的附加内容文件。")
            }
            guard (try? item.archive.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  FileManager.default.isReadableFile(atPath: item.archive.path) else {
                throw StudioError("无法读取附加内容文件 \(item.archive.lastPathComponent)。")
            }
            if item.enabled, let copies = enabledIDs[item.titleID], copies.count > 1 {
                throw StudioError("Title ID \(item.title) 有多份附加内容。请先停用已启用的版本。")
            }
        }
    }

    private struct Container {
        let archive: URL
        let metadata: [String: Any]
        let rows: [Row]
    }

    private struct Row {
        let item: SwitchDLCItem
        let metadata: [String: Any]
    }

    private static func updated(_ source: [Container], to entries: [SwitchDLCItem]) -> [[String: Any]] {
        var pending = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        var contents: [[String: Any]] = []
        var lastArchive: URL?
        for container in source {
            let rows = container.rows.compactMap { original -> [String: Any]? in
                guard let item = pending.removeValue(forKey: original.item.id) else { return nil }
                var metadata = original.metadata
                metadata["is_enabled"] = item.enabled
                return metadata
            }
            if !rows.isEmpty || container.rows.isEmpty {
                var metadata = container.metadata
                metadata["dlc_nca_list"] = rows
                lastArchive = container.archive
                contents.append(metadata)
            }
        }
        // Keep native container and row ordering. Ryubing takes the first enabled copy of a Title ID.
        for item in entries where pending[item.id] != nil {
            let row: [String: Any] = [
                "path": item.ncaPath,
                "title_id": NSNumber(value: item.titleID),
                "is_enabled": item.enabled,
            ]
            if lastArchive == item.archive, let index = contents.indices.last,
               var rows = contents[index]["dlc_nca_list"] as? [[String: Any]] {
                rows.append(row)
                contents[index]["dlc_nca_list"] = rows
            } else {
                lastArchive = item.archive
                contents.append(["path": item.archive.path, "dlc_nca_list": [row]])
            }
        }
        return contents
    }

    private func read() throws -> [Container] {
        try validateLocation()
        let descriptor = open(document.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if descriptor < 0, errno == ENOENT { return [] }
        guard descriptor >= 0 else { throw Self.unreadable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= Self.maximumSize,
              let data = try file.read(upToCount: Self.maximumSize + 1), data.count <= Self.maximumSize,
              let containers = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            throw Self.unreadable
        }
        var seen: Set<SwitchDLCItem.ID> = []
        return try containers.map { container in
            guard let path = container["path"] as? String, path.hasPrefix("/"), !path.utf8.contains(0),
                  let rows = container["dlc_nca_list"] as? [[String: Any]] else { throw Self.unreadable }
            let archive = URL(fileURLWithPath: path, isDirectory: false)
            let items = try rows.map { row in
                guard let ncaPath = row["path"] as? String, Self.validNCA(ncaPath),
                      let nativeID = row["title_id"] as? NSNumber, CFGetTypeID(nativeID) != CFBooleanGetTypeID(),
                      let id = UInt64(nativeID.stringValue), belongsToGame(id),
                      let enabled = row["is_enabled"] as? NSNumber, CFGetTypeID(enabled) == CFBooleanGetTypeID() else {
                    throw Self.unreadable
                }
                let item = SwitchDLCItem(archive: archive, titleID: id, ncaPath: ncaPath, enabled: enabled.boolValue)
                guard seen.insert(item.id).inserted else { throw Self.unreadable }
                return Row(item: item, metadata: row)
            }
            return Container(archive: archive, metadata: container, rows: items)
        }
    }

    private func validateLocation() throws {
        for directory in [folder.deletingLastPathComponent(), folder] {
            do {
                let metadata = try FileManager.default.attributesOfItem(atPath: directory.path)
                guard metadata[.type] as? FileAttributeType == .typeDirectory else { throw Self.unreadable }
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { }
        }
    }

    private func belongsToGame(_ id: UInt64) -> Bool {
        id & ~0x1FFF == titleID
    }

    private static func validNCA(_ path: String) -> Bool {
        path.hasPrefix("/") && path.dropFirst().hasSuffix(".nca") &&
            path.dropFirst().utf8.count > 4 && !path.dropFirst().contains("/") && !path.utf8.contains(0)
    }

    private static var unreadable: StudioError {
        StudioError("无法读取 Ryubing 的附加内容设置。请在模拟器里检查这个游戏的附加内容。")
    }
}
