import Darwin
import Foundation
import ModernPlatforms

struct SwitchSaveTransfer: Sendable {
    enum Issue: Error, Equatable, Sendable {
        case wirelessLocationChanged
        case destinationLocationChanged
        case sourceLocationChanged
        case backupUnreadable
        case sameSourceAndDestination
        case sourceEmpty
        case edenSizeUnreadable
        case saveFolderUnreadable
        case unsupportedFile
        case inUse
    }

    struct Slot: Identifiable, Hashable, Sendable {
        let engine: ModernEngine
        let userID: String
        let userName: String?
        let folder: URL
        let hasSave: Bool
        var wireless: SwitchWirelessSaveProfile? = nil

        var id: URL { folder }
        var label: String {
            [engine.name, wireless?.label, userName ?? String(userID.suffix(8).uppercased())]
                .compactMap { $0 }.joined(separator: " · ")
        }
    }

    struct Backup: Identifiable, Hashable, Sendable {
        let folder: URL
        let record: BackupRecord
        var id: String { folder.lastPathComponent }
        var contents: URL { folder.appending(path: "Save", directoryHint: .isDirectory) }
        var label: String {
            [record.engine.name, record.wirelessLabel, record.userName ?? String(record.userID.suffix(8).uppercased()),
             Self.timestamp(record.created)].compactMap { $0 }.joined(separator: " · ")
        }

        func matchesOrigin(_ slot: Slot) -> Bool {
            slot.userID == record.userID && slot.engine == record.engine && slot.wireless?.position == record.wireless
        }

        private static func timestamp(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .standard) }
    }

    struct BackupRecord: Codable, Hashable, Sendable {
        let titleID: String
        let engine: ModernEngine
        let userID: String
        let userName: String?
        let created: Date
        var wireless: SwitchWirelessSaveProfile.Position? = nil
        var wirelessLabel: String? = nil
    }

    enum Source: Hashable, Sendable {
        case slot(Slot), backup(Backup)

        var label: String {
            switch self {
            case .slot(let slot): slot.label
            case .backup(let backup): "备份 · \(backup.label)"
            }
        }
    }

    let titleID: String
    let eden: SwitchSystemProfile?
    let ryubing: SwitchSystemProfile?
    let wirelessProfiles: [SwitchWirelessSaveProfile]
    let backupRoot: URL
    let lockRoot: URL

    private static let legacyAccountParent = "0000000000000000"
    private static let zeroUser = String(repeating: "0", count: 32)
    private static let edenSizeFile = ".yuzu_save_size"

    init?(titleID: String, eden: SwitchSystemProfile?, ryubing: SwitchSystemProfile?,
          wirelessProfiles: [SwitchWirelessSaveProfile] = [], backupRoot: URL, lockRoot: URL) {
        guard let id = SwitchTitleID.normalize(titleID) else { return nil }
        self.titleID = id
        self.eden = eden
        self.ryubing = ryubing
        self.wirelessProfiles = wirelessProfiles
        self.backupRoot = backupRoot
        self.lockRoot = lockRoot
    }

    func slots() throws -> [Slot] {
        let edenSlots = try eden.map(edenSlots(in:)) ?? []
        let ryubingSlots = try ryubing.map(ryubingSlots(in:)) ?? []
        var slots = edenSlots + ryubingSlots
        var paths = Set(slots.map { $0.folder.resolvingSymlinksInPath().path })
        for wireless in wirelessProfiles {
            guard let profile = wireless.profile else { continue }
            let localSlots = try? (wireless.console == .switchConsole ? self.edenSlots(in: profile) : self.ryubingSlots(in: profile))
            for var slot in localSlots ?? [] where paths.insert(slot.folder.resolvingSymlinksInPath().path).inserted {
                slot.wireless = wireless
                slots.append(slot)
            }
        }
        return slots.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    func backups() throws -> [Backup] {
        try Self.directories(in: backupRoot).compactMap { folder in
            let summary = folder.appending(path: "Backup.json")
            guard let bytes = try? Self.readSmallFile(summary, maximum: 8192),
                  let record = try? JSONDecoder().decode(BackupRecord.self, from: bytes), record.titleID == titleID else {
                return nil
            }
            let backup = Backup(folder: folder, record: record)
            return (try? Self.type(of: backup.contents)) == .typeDirectory ? backup : nil
        }.sorted { $0.record.created > $1.record.created }
    }

    @discardableResult
    func copy(from source: Source, to destination: Slot) throws -> Backup? {
        var wireless = [destination.wireless].compactMap { $0 }
        if case .slot(let slot) = source, let local = slot.wireless { wireless.append(local) }
        guard wireless.allSatisfy(wirelessProfiles.contains) else {
            throw Issue.wirelessLocationChanged
        }
        let profiles = wireless.map { (root: $0.root, console: $0.console) }
        return try LocalWirelessSession.withIdleSwitchProfiles(profiles) {
            try copyBetweenSlots(from: source, to: destination)
        }
    }

    private func copyBetweenSlots(from source: Source, to destination: Slot) throws -> Backup? {
        let files = FileManager.default
        try files.createDirectory(at: lockRoot, withIntermediateDirectories: true)
        let titleLock = try Self.openLock(lockRoot.appending(path: "\(titleID).lock"), create: true)
        defer { close(titleLock) }

        let current = try slots()
        guard let target = current.first(where: { Self.sameSlot($0, destination) }) else {
            throw Issue.destinationLocationChanged
        }
        let original: URL
        var ryubingRoots: Set<URL> = []
        if target.engine == .ryubing { ryubingRoots.insert(target.folder.deletingLastPathComponent()) }
        switch source {
        case .slot(let slot):
            guard let currentSource = current.first(where: { Self.sameSlot($0, slot) }) else {
                throw Issue.sourceLocationChanged
            }
            original = currentSource.folder
            if slot.engine == .ryubing { ryubingRoots.insert(original.deletingLastPathComponent()) }
        case .backup(let requested):
            guard let backup = try backups().first(where: { $0.id == requested.id && $0.record == requested.record }) else {
                throw Issue.backupUnreadable
            }
            original = backup.contents
        }

        guard original.resolvingSymlinksInPath().path != target.folder.resolvingSymlinksInPath().path else {
            throw Issue.sameSourceAndDestination
        }
        var mountLocks: [Int32] = []
        defer { for lock in mountLocks { close(lock) } }
        for root in ryubingRoots.sorted(by: { $0.path < $1.path }) {
            let lock = root.appending(path: ".lock")
            if try Self.type(of: lock) != nil { mountLocks.append(try Self.openLock(lock, create: false)) }
        }

        let sourceFiles = try Self.gameFiles(in: original)
        guard !sourceFiles.isEmpty else { throw Issue.sourceEmpty }
        let targetFiles = try Self.gameFiles(in: target.folder)
        let stage = target.folder.deletingLastPathComponent().appending(path: ".studio-save-\(UUID().uuidString)",
                                                                        directoryHint: .isDirectory)
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: stage) }
        try Self.copy(sourceFiles, to: stage)
        if target.engine == .eden {
            let metadata = target.folder.appending(path: Self.edenSizeFile)
            if let type = try Self.type(of: metadata) {
                guard type == .typeRegular else { throw Issue.edenSizeUnreadable }
                try Self.copy([metadata], to: stage)
            }
        }

        let backup = targetFiles.isEmpty ? nil : try backup(targetFiles, from: target)
        guard renamex_np(stage.path, target.folder.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return backup
    }

    private static func sameSlot(_ first: Slot, _ second: Slot) -> Bool {
        first.id == second.id && first.userID == second.userID && first.engine == second.engine &&
            first.wireless == second.wireless
    }

    private func edenSlots(in profile: SwitchSystemProfile) throws -> [Slot] {
        let root = profile.saveRoot.resolvingSymlinksInPath()
        let names = Self.edenNames(at: profile.accountProfiles)
        let masked = String(titleID.dropLast(2)) + "00"
        var slots: [String: Slot] = [:]
        for account in try Self.directories(in: root.appending(path: "account")) {
            let id = account.lastPathComponent.lowercased()
            guard SwitchTitleID.isHex(id, count: 32), id != Self.zeroUser else { continue }
            let game = account.appending(path: masked)
            let payload = game.appending(path: "0", directoryHint: .isDirectory)
            guard try Self.type(of: game) == .typeDirectory, try Self.type(of: payload) == .typeDirectory else { continue }
            slots[id] = try Self.slot(engine: .eden, id: id, name: names[id], folder: payload)
        }
        for account in try Self.directories(in: root.appending(path: Self.legacyAccountParent)) {
            let name = account.lastPathComponent.lowercased()
            guard SwitchTitleID.isHex(name, count: 32), name != Self.zeroUser else { continue }
            let id = Self.reversingHexBytes(name)
            let payload = account.appending(path: titleID, directoryHint: .isDirectory)
            guard slots[id] == nil, try Self.type(of: payload) == .typeDirectory else { continue }
            slots[id] = try Self.slot(engine: .eden, id: id, name: names[id], folder: payload)
        }
        return Array(slots.values)
    }

    private func ryubingSlots(in profile: SwitchSystemProfile) throws -> [Slot] {
        let names = Self.ryubingNames(at: profile.accountProfiles)
        return try Self.directories(in: profile.saveRoot.resolvingSymlinksInPath()).compactMap { entry in
            guard SwitchTitleID.isHex(entry.lastPathComponent, count: 16) else { return nil }
            let committed = entry.appending(path: "0", directoryHint: .isDirectory)
            let working = entry.appending(path: "1", directoryHint: .isDirectory)
            let payload = try Self.type(of: committed) == nil ? working : committed
            guard try Self.type(of: payload) == .typeDirectory else { return nil }
            let primary = entry.appending(path: "ExtraData0")
            let secondary = entry.appending(path: "ExtraData1")
            let metadata = try Self.type(of: primary) == nil ? secondary : primary
            guard let header = try? Self.readSmallFile(metadata, maximum: 0x200), header.count == 0x200,
                  String(format: "%016llX", Self.littleEndian(header[0..<8])) == titleID,
                  header[0x20] == 1, header[0x21] == 0, Self.littleEndian(header[0x22..<0x24]) == 0 else { return nil }
            let id = String(format: "%016llx%016llx", Self.littleEndian(header[8..<16]), Self.littleEndian(header[16..<24]))
            guard id != Self.zeroUser else { return nil }
            return try Self.slot(engine: .ryubing, id: id, name: names[id], folder: payload)
        }
    }

    private static func slot(engine: ModernEngine, id: String, name: String?, folder: URL) throws -> Slot {
        let hasSave = try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { !isHostMetadata($0) }
        return Slot(engine: engine, userID: id, userName: name, folder: folder, hasSave: hasSave)
    }

    private func backup(_ sources: [URL], from target: Slot) throws -> Backup {
        let files = FileManager.default
        try files.createDirectory(at: backupRoot, withIntermediateDirectories: true)
        let folder = backupRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let record = BackupRecord(titleID: titleID, engine: target.engine, userID: target.userID, userName: target.userName,
                                  created: .now, wireless: target.wireless?.position, wirelessLabel: target.wireless?.label)
        let backup = Backup(folder: folder, record: record)
        do {
            try files.createDirectory(at: backup.contents, withIntermediateDirectories: true)
            try Self.copy(sources, to: backup.contents)
            try JSONEncoder().encode(record).write(to: folder.appending(path: "Backup.json"), options: .atomic)
            return backup
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    private static func gameFiles(in folder: URL) throws -> [URL] {
        guard try type(of: folder) == .typeDirectory else { throw Issue.saveFolderUnreadable }
        let files = FileManager.default
        let roots = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { !isHostMetadata($0.lastPathComponent) }
        for root in roots {
            if try type(of: root) == .typeRegular { continue }
            guard try type(of: root) == .typeDirectory else { throw Issue.unsupportedFile }
            var readError: Error?
            guard let tree = files.enumerator(at: root, includingPropertiesForKeys: nil, errorHandler: { _, error in
                readError = error
                return false
            }) else { throw Issue.unsupportedFile }
            for case let item as URL in tree {
                guard let type = try type(of: item), type == .typeDirectory || type == .typeRegular else {
                    throw Issue.unsupportedFile
                }
            }
            if let readError { throw readError }
        }
        return roots
    }

    private static func isHostMetadata(_ name: String) -> Bool { name == edenSizeFile || name == ".DS_Store" }

    private static func directories(in folder: URL) throws -> [URL] {
        guard try type(of: folder) == .typeDirectory else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { (try? type(of: $0)) == .typeDirectory }
    }

    private static func type(of url: URL) throws -> FileAttributeType? {
        do { return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return nil }
    }

    private static func readSmallFile(_ url: URL, maximum: Int) throws -> Data? {
        guard try type(of: url) == .typeRegular, let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= maximum else { return nil }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: maximum + 1), data.count <= maximum else { return nil }
        return data
    }

    private static func copy(_ sources: [URL], to folder: URL) throws {
        for source in sources {
            try FileManager.default.copyItem(at: source, to: folder.appending(path: source.lastPathComponent))
        }
    }

    private static func openLock(_ url: URL, create: Bool) throws -> Int32 {
        let flags = O_CLOEXEC | O_NOFOLLOW | (create ? O_CREAT | O_RDWR : O_RDONLY)
        let descriptor = open(url.path, flags, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
              flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw Issue.inUse
        }
        return descriptor
    }

    private static func littleEndian(_ bytes: Data.SubSequence) -> UInt64 {
        bytes.reversed().reduce(0) { ($0 << 8) | UInt64($1) }
    }

    private static func reversingHexBytes(_ text: String) -> String {
        let bytes = Array(text.utf8)
        let reversed = stride(from: bytes.count - 2, through: 0, by: -2).flatMap { bytes[$0..<($0 + 2)] }
        return String(decoding: reversed, as: UTF8.self)
    }

    private static func ryubingNames(at url: URL) -> [String: String] {
        struct User: Decodable { let user_id: String; let name: String }
        struct Accounts: Decodable { let profiles: [User] }
        guard let data = try? readSmallFile(url, maximum: 256 * 1024),
              let accounts = try? JSONDecoder().decode(Accounts.self, from: data) else { return [:] }
        return Dictionary(accounts.profiles.map { ($0.user_id.lowercased(), $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    private static func edenNames(at url: URL) -> [String: String] {
        guard let data = try? readSmallFile(url, maximum: 8192), data.count >= 0x650 else { return [:] }
        var names: [String: String] = [:]
        // Eden's ProfileDataRaw has a 16-byte header followed by eight UserRaw records.
        for offset in stride(from: 0x10, to: 0x650, by: 0xC8) {
            let id = data[offset..<(offset + 16)].map { String(format: "%02x", $0) }.joined()
            let name = String(decoding: data[(offset + 0x28)..<(offset + 0x48)].prefix(while: { $0 != 0 }), as: UTF8.self)
            if id != zeroUser, !name.isEmpty { names[id] = name }
        }
        return names
    }
}
