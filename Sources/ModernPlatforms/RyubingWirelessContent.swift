import CoreFoundation
import Darwin
import Foundation
import ROMCatalog

public struct RyubingWirelessContent: Sendable {
    let players: [Bool]

    public init(first: Bool = true, second: Bool = true) {
        players = [first, second]
    }
}

struct RyubingWirelessContentSession: Sendable {
    let root: URL
    let id: UUID
    let labels: [String?]

    func restore() throws {
        try RyubingWirelessContentOverlay.restore(root: root, id: id)
    }
}

enum RyubingWirelessContentOverlay {
    enum Issue: LocalizedError, Equatable {
        case invalidProfiles, invalidJournal, invalidSettings(String), missingPackage(String), unrelatedPackage(String)

        var errorDescription: String? {
            switch self {
            case .invalidProfiles: "无法访问 Ryubing 的联机内容目录。"
            case .invalidJournal: "无法恢复 Ryubing 联机前的内容设置。请检查该配对目录中的备份。"
            case .invalidSettings(let name): "无法读取 Ryubing 的游戏内容设置「\(name)」。"
            case .missingPackage(let name): "所选的 Ryubing 更新或 DLC 文件「\(name)」当前无法读取。"
            case .unrelatedPackage(let name): "Ryubing 内容包「\(name)」与本次联机的游戏编号不匹配。"
            }
        }
    }

    struct Documents: Codable, Equatable, Sendable {
        let updates: Data?
        let dlc: Data?
    }

    struct Selection {
        let documents: Documents
        let label: String
    }

    struct PlayerContent {
        let number: Int
        let titleID: String
        let selection: Selection
    }

    private struct Original: Codable {
        let number: Int
        let titleID: String
        let documents: Documents
    }

    private struct Journal: Codable {
        let id: UUID
        let players: [Original]
    }

    private static let updatesLimit = 1024 * 1024
    private static let dlcLimit = 4 * 1024 * 1024
    private static let journalLimit = 16 * 1024 * 1024

    static func selection(for titleID: String, profile: SwitchSystemProfile, game: URL) throws -> Selection {
        let title = try baseID(titleID)
        let source = profile.directory.resolvingSymlinksInPath()
        let documents = try readDocuments(profile: source, titleID: titleID)
        let update = try selectedUpdate(from: documents.updates, game: game, keys: profile.keys, title: title)
        let dlc = try selectedDLC(from: documents.dlc, keys: profile.keys, title: title)
        let label = [update?.lastPathComponent ?? "本体", "DLC \(dlc.count) 项"].joined(separator: " · ")
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let updatesData = try update.map { try JSONSerialization.data(withJSONObject:
            ["selected": $0.path, "paths": [$0.path]], options: options) }
        let dlcData = try dlc.rows.isEmpty ? nil : JSONSerialization.data(withJSONObject: dlc.rows, options: options)
        return Selection(documents: Documents(updates: updatesData, dlc: dlcData), label: label)
    }

    // The existing pair lease must cover preparation, both windows, and restoration.
    static func activate(_ content: [PlayerContent], root: URL) throws -> RyubingWirelessContentSession? {
        guard !content.isEmpty else { return nil }
        try validatePlayers(content.map(\.number))
        let id = UUID()
        var originals: [Original] = []
        var labels = [String?](repeating: nil, count: 2)
        for player in content {
            let profile = profileURL(root, player.number)
            let previous = try readDocuments(profile: profile, titleID: player.titleID)
            labels[player.number - 1] = player.selection.label
            if previous != player.selection.documents {
                originals.append(Original(number: player.number, titleID: player.titleID, documents: previous))
            }
        }
        let session = RyubingWirelessContentSession(root: root, id: id, labels: labels)
        guard !originals.isEmpty else { return session }
        let journal = journalURL(root)
        let bytes = try JSONEncoder().encode(Journal(id: id, players: originals))
        guard bytes.count <= journalLimit, try readRegular(journal, limit: journalLimit) == nil else {
            throw Issue.invalidJournal
        }
        try Task.checkCancellation()
        try bytes.write(to: journal, options: .atomic)
        do {
            for player in content where originals.contains(where: { $0.number == player.number }) {
                try writeDocuments(player.selection.documents, profile: profileURL(root, player.number), titleID: player.titleID)
            }
        } catch {
            try restore(root: root, id: id)
            throw error
        }
        return session
    }

    static func restore(root: URL, id: UUID? = nil) throws {
        let journal = journalURL(root)
        guard let bytes = try readRegular(journal, limit: journalLimit) else { return }
        guard let data = try? JSONDecoder().decode(Journal.self, from: bytes),
              id == nil || id == data.id else { throw Issue.invalidJournal }
        try validatePlayers(data.players.map(\.number))
        // Check every path and bound before writing anything recovered from the journal.
        for player in data.players {
            _ = try gameFolder(profileURL(root, player.number), titleID: player.titleID, create: false)
            guard (player.documents.updates?.count ?? 0) <= updatesLimit,
                  (player.documents.dlc?.count ?? 0) <= dlcLimit else { throw Issue.invalidJournal }
        }
        for player in data.players {
            try writeDocuments(player.documents, profile: profileURL(root, player.number), titleID: player.titleID)
        }
        try FileManager.default.removeItem(at: journal)
    }

    private static func selectedUpdate(from data: Data?, game: URL, keys: URL, title: UInt64) throws -> URL? {
        guard let data else { return nil }
        let invalid = Issue.invalidSettings("updates.json")
        guard let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw invalid }
        var native: [String: Any] = [:]
        for (name, value) in fields {
            let key = name.lowercased()
            if ["selected", "paths"].contains(key), native.updateValue(value, forKey: key) != nil { throw invalid }
        }
        guard (native["selected"] == nil || native["selected"] is String),
              (native["paths"] == nil || native["paths"] is [String]) else { throw invalid }
        guard let selected = native["selected"] as? String, !selected.isEmpty else { return nil }
        let file = try package(selected)
        guard file != game.resolvingSymlinksInPath().standardizedFileURL,
              (try? SwitchDLCArchive.containsUpdate(file, keys: keys, baseTitleID: title)) == true else {
            throw Issue.unrelatedPackage(file.lastPathComponent)
        }
        return file
    }

    private static func selectedDLC(from data: Data?, keys: URL, title: UInt64)
        throws -> (rows: [[String: Any]], count: Int) {
        guard let data else { return ([], 0) }
        let invalid = Issue.invalidSettings("dlc.json")
        guard let containers = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { throw invalid }
        var selected = Set<UInt64>()
        var output: [[String: Any]] = []
        for container in containers {
            guard let path = container["path"] as? String,
                  let entries = container["dlc_nca_list"] as? [[String: Any]] else { throw invalid }
            var enabled: [(id: UInt64, path: String)] = []
            for entry in entries {
                guard let active = entry["is_enabled"] as? NSNumber,
                      CFGetTypeID(active) == CFBooleanGetTypeID() else { throw invalid }
                if !active.boolValue { continue }
                guard let rawID = entry["title_id"] as? NSNumber, CFGetTypeID(rawID) != CFBooleanGetTypeID(),
                      let id = UInt64(rawID.stringValue), id & ~0x1FFF == title, id & 0x1000 != 0,
                      let nca = entry["path"] as? String,
                      nca.hasPrefix("/"), nca.hasSuffix(".nca"), nca.utf8.count > 5,
                      !nca.dropFirst().contains("/"), !nca.contains("\\"), !nca.utf8.contains(0),
                      selected.insert(id).inserted else { throw invalid }
                enabled.append((id, nca))
            }
            if enabled.isEmpty { continue }
            let file = try package(path)
            guard let actual = try? SwitchDLCArchive.inspect(file, keys: keys, titleID: title),
                  enabled.allSatisfy({ item in actual.contains { $0.titleID == item.id && $0.path == item.path } }) else {
                throw Issue.unrelatedPackage(file.lastPathComponent)
            }
            let rows: [[String: Any]] = enabled.map { ["path": $0.path, "title_id": NSNumber(value: $0.id), "is_enabled": true] }
            output.append(["path": file.path, "dlc_nca_list": rows])
        }
        return (output, selected.count)
    }

    private static func readDocuments(profile: URL, titleID: String) throws -> Documents {
        let folder = try gameFolder(profile, titleID: titleID, create: false)
        return Documents(updates: try readRegular(folder.appending(path: "updates.json"), limit: updatesLimit),
                         dlc: try readRegular(folder.appending(path: "dlc.json"), limit: dlcLimit))
    }

    private static func writeDocuments(_ documents: Documents, profile: URL, titleID: String) throws {
        let folder = try gameFolder(profile, titleID: titleID, create: documents.updates != nil || documents.dlc != nil)
        for (name, bytes, limit) in [("updates.json", documents.updates, updatesLimit), ("dlc.json", documents.dlc, dlcLimit)] {
            let location = folder.appending(path: name)
            let previous = try readRegular(location, limit: limit)
            if let bytes {
                guard bytes.count <= limit else { throw Issue.invalidSettings(name) }
                if bytes != previous { try bytes.write(to: location, options: .atomic) }
            } else if previous != nil {
                try FileManager.default.removeItem(at: location)
            }
        }
    }

    private static func validatePlayers(_ players: [Int]) throws {
        guard !players.isEmpty, Set(players).count == players.count,
              players.allSatisfy({ [1, 2].contains($0) }) else { throw Issue.invalidProfiles }
    }

    private static func baseID(_ titleID: String) throws -> UInt64 {
        guard titleID.utf8.count == 16, let value = UInt64(titleID, radix: 16), value != 0,
              String(format: "%016llx", value) == titleID, value & 0x1FFF == 0 else { throw Issue.invalidProfiles }
        return value
    }

    private static func gameFolder(_ profile: URL, titleID: String, create: Bool) throws -> URL {
        _ = try baseID(titleID)
        let games = profile.appending(path: "games", directoryHint: .isDirectory)
        let title = games.appending(path: titleID, directoryHint: .isDirectory)
        for folder in [profile, games, title] {
            var info = stat()
            if lstat(folder.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR else { throw Issue.invalidProfiles }
            } else {
                guard errno == ENOENT else { throw Issue.invalidProfiles }
                if create {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                            attributes: [.posixPermissions: 0o700])
                }
            }
        }
        return title
    }

    private static func package(_ path: String) throws -> URL {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw Issue.invalidSettings("游戏内容路径") }
        let url = URL(fileURLWithPath: path, isDirectory: false).resolvingSymlinksInPath().standardizedFileURL
        let token = url.startAccessingSecurityScopedResource()
        defer { if token { url.stopAccessingSecurityScopedResource() } }
        var info = stat()
        guard ["nsp", "xci"].contains(url.pathExtension.lowercased()),
              lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0,
              FileManager.default.isReadableFile(atPath: url.path) else { throw Issue.missingPackage(url.lastPathComponent) }
        return url
    }

    private static func readRegular(_ url: URL, limit: Int) throws -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if descriptor < 0, errno == ENOENT { return nil }
        let invalid = Issue.invalidSettings(url.lastPathComponent)
        guard descriptor >= 0 else { throw invalid }
        let reader = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? reader.close() }
        var before = stat()
        var after = stat()
        guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size > 0, before.st_size <= limit,
              let bytes = try reader.read(upToCount: Int(before.st_size)), bytes.count == before.st_size,
              fstat(descriptor, &after) == 0, after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec else { throw invalid }
        return bytes
    }

    private static func profileURL(_ root: URL, _ number: Int) -> URL {
        root.appending(path: "Player \(number)", directoryHint: .isDirectory)
    }

    private static func journalURL(_ root: URL) -> URL { root.appending(path: ".ryubing-content-restore.json") }
}
