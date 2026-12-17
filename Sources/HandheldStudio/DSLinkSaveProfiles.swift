import Darwin
import Foundation

struct DSLinkSaveProfiles {
    enum Start: Hashable {
        case resume
        case fresh
        case restore(Round.ID)
    }

    struct Round: Identifiable {
        enum ID: Codable, Hashable {
            case legacy
            case saved(UUID)
        }

        let id: ID
        let title: String
    }

    struct Status {
        let active: Round
        let previous: [Round]
        let availableSides: Set<CableSaveSide>
        let needsLegacyVerification: Bool
    }

    final class Prepared {
        let requiresPreparedSaves: Bool
        private let lock: SaveProfileAccess
        private let round: URL
        private let metadataFile: URL
        private var pending: Metadata?

        fileprivate init(lock: SaveProfileAccess, round: URL, metadataFile: URL,
                         pending: Metadata?, requiresPreparedSaves: Bool) {
            self.lock = lock
            self.round = round
            self.metadataFile = metadataFile
            self.pending = pending
            self.requiresPreparedSaves = requiresPreparedSaves
        }

        func role(_ number: Int) -> URL { DSLinkSaveProfiles.role(number, in: round) }

        func commit(saveSizes: [Int]) throws {
            try DSLinkSaveBaseline.recordSaveSizes(saveSizes, in: round)
            guard let pending else { return }
            try JSONEncoder().encode(pending).write(to: metadataFile, options: .atomic)
            self.pending = nil
        }

        // Keep the room lease until the parent has confirmed both children stopped.
        func discard() {
            guard pending != nil else { return }
            try? FileManager.default.removeItem(at: round)
            pending = nil
        }
    }

    fileprivate struct Metadata: Codable {
        struct Entry: Codable {
            let id: Round.ID
            let created: Date?
        }

        var active: Round.ID
        var entries: [Entry]

        static var legacy: Self { .init(active: .legacy, entries: [.init(id: .legacy, created: nil)]) }
    }

    let paths: StudioPaths
    let first: Game
    let second: Game

    private var games: [Game] { [first, second] }
    var directory: URL {
        paths.gameDirectory(first).appending(path: "DS Link", directoryHint: .isDirectory)
            .appending(path: second.id.uuidString, directoryHint: .isDirectory)
    }
    private var rounds: URL { directory.appending(path: "Rounds", directoryHint: .isDirectory) }
    private var metadataFile: URL { directory.appending(path: "Rounds.json") }

    func role(_ number: Int, in round: URL) -> URL { Self.role(number, in: round) }

    private static func role(_ number: Int, in round: URL) -> URL {
        round.appending(path: "Player \(number)", directoryHint: .isDirectory)
    }

    func selectedDirectory() throws -> URL { roundDirectory(try selectedMetadata().active) }

    func lockWorkspace() throws -> SaveProfileAccess {
        guard games.allSatisfy({ $0.platform == .ds }) else {
            throw StudioError("请选择两款 DS 游戏。")
        }
        try makeDirectory(directory)
        return try SaveProfileAccess(directory)
    }

    func lockRoles(in round: URL) throws -> [SaveProfileAccess] {
        try games.indices.map { index in
            let folder = role(index + 1, in: round)
            try makeDirectory(folder)
            return try SaveProfileAccess(folder)
        }
    }

    func status() throws -> Status {
        let metadata = try selectedMetadata()
        let current = roundDirectory(metadata.active)
        let baseline = try DSLinkSaveBaseline.read(in: current)
        let sides: [CableSaveSide] = [.player1, .player2]
        let present = sides.compactMap { side -> (CableSaveSide, Int)? in
            let file = role(side.rawValue, in: current).appending(path: "Game.sav")
            var info = stat()
            guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  DSDownloadPlaySaves.batterySizes.contains(Int(info.st_size)) else { return nil }
            return (side, Int(info.st_size))
        }
        let available = present.compactMap { side, bytes in
            baseline?.expectedSize(for: side.rawValue) == bytes ? side : nil
        }
        let needsLegacyVerification = metadata.active == .legacy &&
            present.contains { baseline?.expectedSize(for: $0.0.rawValue) == nil }
        guard let selected = metadata.entries.first(where: { $0.id == metadata.active }) else { throw missingRound() }
        let previous = metadata.entries.reversed().filter { $0.id != metadata.active }.map(displayRound)
        return Status(active: displayRound(selected), previous: previous, availableSides: Set(available),
                      needsLegacyVerification: needsLegacyVerification)
    }

    func prepare(_ start: Start = .resume, confirmSoloSelection: () throws -> Void = {}) throws -> Prepared {
        let lock = try lockWorkspace()
        var metadata = try selectedMetadata()
        let current = roundDirectory(metadata.active)
        let currentLocks = try lockRoles(in: current)
        defer { withExtendedLifetime(currentLocks) {} }
        switch start {
        case .resume:
            _ = try baseline(in: current, legacy: metadata.active == .legacy)
            return Prepared(lock: lock, round: current, metadataFile: metadataFile, pending: nil,
                            requiresPreparedSaves: metadata.active != .legacy)
        case .fresh:
            let soloLocks = try lockSoloSaves()
            defer { withExtendedLifetime(soloLocks) {} }
            try confirmSoloSelection()
            let captures = try games.map { game in
                let paired = game.slot2.flatMap { $0.pair == nil ? nil : $0 }
                let source = paired.map { paths.slot2DSSave(game, cartridge: $0) } ?? paths.dsBatteryURL(game)
                let save = try Slot2PairedSaves.readBattery(source, platform: .ds)
                let expectsSave = paired.map { $0.pair?.dsHadSave == true } ?? (game.dsSaveProfile != nil)
                guard save != nil || !expectsSave else {
                    throw StudioError("找不到「\(game.title)」当前选用的单人存档。")
                }
                return save
            }
            let freshBaseline = try DSLinkSaveBaseline.capture(games: games, batteries: captures)
            return try stage(copying: current, replacing: captures, baseline: freshBaseline, from: &metadata, lock: lock)
        case .restore(let id):
            guard metadata.entries.contains(where: { $0.id == id }) else { throw missingRound() }
            let source = roundDirectory(id)
            let sourceLocks = source == current ? [] : try lockRoles(in: source)
            defer { withExtendedLifetime(sourceLocks) {} }
            let savedBaseline = try baseline(in: source, legacy: id == .legacy)
            return try stage(copying: source, replacing: nil, baseline: savedBaseline, from: &metadata, lock: lock)
        }
    }

    private func baseline(in round: URL, legacy: Bool) throws -> DSLinkSaveBaseline {
        if let expected = try DSLinkSaveBaseline.read(in: round) {
            try expected.verify(first: first, second: second)
            return expected
        }
        guard legacy else { throw missingRound() }
        // The previous app did not record what storage the running cartridge exposed.
        // Reported core lengths at readiness anchor legacy files before they can be adopted.
        let baseline = try DSLinkSaveBaseline.capture(games: games, batteries: [nil, nil])
        try baseline.write(in: round)
        return baseline
    }

    private func stage(copying source: URL, replacing batteries: [Data?]?, baseline: DSLinkSaveBaseline,
                       from metadata: inout Metadata, lock: SaveProfileAccess) throws -> Prepared {
        try makeDirectory(rounds)
        let next = Round.ID.saved(UUID())
        let folder = roundDirectory(next)
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var staged = false
        defer { if !staged { try? files.removeItem(at: folder) } }
        for index in games.indices {
            let previous = role(index + 1, in: source)
            let newRole = role(index + 1, in: folder)
            try makeDirectory(newRole)
            for item in try files.contentsOfDirectory(at: previous, includingPropertiesForKeys: nil)
                where item.lastPathComponent != ".link.lock" && (batteries == nil || item.lastPathComponent != "Game.sav") {
                try verifyCopyable(item)
                try files.copyItem(at: item, to: newRole.appending(path: item.lastPathComponent))
            }
            if let seed = batteries?[index] {
                try seed.write(to: newRole.appending(path: "Game.sav"))
            }
        }
        try baseline.write(in: folder)
        if metadata.active == .legacy && !hasLegacyBattery {
            metadata.entries.removeAll { $0.id == .legacy }
        }
        metadata.active = next
        metadata.entries.append(.init(id: next, created: .now))
        staged = true
        return Prepared(lock: lock, round: folder, metadataFile: metadataFile, pending: metadata,
                        requiresPreparedSaves: true)
    }

    private var hasLegacyBattery: Bool {
        games.indices.contains { index in
            let url = role(index + 1, in: directory).appending(path: "Game.sav")
            var info = stat()
            return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        }
    }

    private func roundDirectory(_ id: Round.ID) -> URL {
        switch id {
        case .legacy: directory
        case .saved(let id): rounds.appending(path: id.uuidString, directoryHint: .isDirectory)
        }
    }

    private func selectedMetadata() throws -> Metadata {
        let descriptor = open(metadataFile.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if descriptor < 0, errno == ENOENT { return .legacy }
        guard descriptor >= 0 else { throw missingRound() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1...4 * 1024 * 1024).contains(info.st_size),
              let data = try handle.read(upToCount: Int(info.st_size)), data.count == info.st_size,
              let metadata = try? JSONDecoder().decode(Metadata.self, from: data),
              Set(metadata.entries.map(\.id)).count == metadata.entries.count,
              metadata.entries.contains(where: { $0.id == metadata.active }) else { throw missingRound() }
        return metadata
    }

    private func displayRound(_ entry: Metadata.Entry) -> Round {
        let title = entry.created?.formatted(date: .abbreviated, time: .standard) ?? "原有联机进度"
        return Round(id: entry.id, title: title)
    }

    private func lockSoloSaves() throws -> [SaveProfileAccess] {
        try Set(games.map(paths.gameDirectory)).sorted { $0.path < $1.path }.map { folder in
            try makeDirectory(folder)
            return try SaveProfileAccess(folder)
        }
    }

    private func verifyCopyable(_ root: URL) throws {
        func validItem(_ url: URL) throws -> Bool {
            let data = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
            guard data.isSymbolicLink == false, data.isRegularFile == true || data.isDirectory == true else {
                throw StudioError("联机存档目录包含链接或特殊文件。")
            }
            return data.isDirectory == true
        }
        guard try validItem(root) else { return }
        var readError: Error?
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, errorHandler: { _, error in
            readError = error
            return false
        })
        guard let files else { throw missingRound() }
        for case let item as URL in files { _ = try validItem(item) }
        if let readError { throw readError }
    }

    private func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw missingRound() }
    }

    private func missingRound() -> StudioError { StudioError("无法读取这组 DS 联机进度。") }
}
