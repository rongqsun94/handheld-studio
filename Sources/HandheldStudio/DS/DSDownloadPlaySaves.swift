import CryptoKit
import Darwin
import Foundation

enum DSDownloadPlaySelection: Equatable {
    case migrated
    case previous
}

struct DSDownloadPlayAdoption: Codable, Hashable {
    let sourceID: UUID
    let profile: UUID
    let previousHostProfile: UUID?
    let previousSourceProfile: UUID?
    let previousHostHadSave: Bool
    let previousSourceHadSave: Bool
    var date: Date? = nil
    var previousHostROM: String? = nil
    var previousSourceROM: String? = nil

    func selection(host: Game, source: Game) -> DSDownloadPlaySelection? {
        guard source.id == sourceID else { return nil }
        if host.dsSaveProfile == profile && source.dsSaveProfile == profile { return .migrated }
        if host.dsSaveProfile == previousHostProfile && source.dsSaveProfile == previousSourceProfile {
            return .previous
        }
        return nil
    }

    func profiles(for selection: DSDownloadPlaySelection) -> (host: UUID?, source: UUID?) {
        switch selection {
        case .migrated: (profile, profile)
        case .previous: (previousHostProfile, previousSourceProfile)
        }
    }
}

struct DSDownloadPlaySaves {
    let paths: StudioPaths
    let host: Game
    let source: Game

    private var games: [Game] { [host, source] }
    private var root: URL { paths.gameDirectory(host).appending(path: "DS Download Play", directoryHint: .isDirectory) }
    var directory: URL { root.appending(path: source.id.uuidString, directoryHint: .isDirectory) }

    func role(_ number: Int) -> URL { Self.role(number, in: directory) }

    private var baselineFile: URL { directory.appending(path: "Baseline.json") }
    // The lock must stay put when archiving and replacing the working directory.
    private var lockDirectory: URL {
        root.appending(path: ".Locks/\(source.id.uuidString)", directoryHint: .isDirectory)
    }

    private struct Digest: Codable, Equatable {
        let size: Int
        let sha256: String

        init(_ data: Data) {
            size = data.count
            sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }

    private struct Baseline: Codable, Equatable {
        let gameID: UUID
        let cartridge: Digest
        let profile: UUID?
        let save: Digest?
    }

    private struct CapturedSaves {
        let baseline: [Baseline]
        let data: [Data?]
    }

    // Supported cartridge save lengths in melonDS's CartRetail table.
    static let batterySizes: Set<Int> = [
        512, 8 * 1024, 64 * 1024, 128 * 1024, 256 * 1024, 512 * 1024,
        1024 * 1024, 8 * 1024 * 1024, 16 * 1024 * 1024, 64 * 1024 * 1024
    ]

    @discardableResult
    func prepare(startFresh: Bool = false) throws -> SaveProfileAccess {
        let workLock = try lockWorkspace()
        let soloLocks = try lockSoloSaves()
        defer { withExtendedLifetime(soloLocks) {} }
        let current = try captureSoloSaves()
        if FileManager.default.fileExists(atPath: directory.path) {
            let roleLocks = try lockRoles()
            defer { withExtendedLifetime(roleLocks) {} }
            if startFresh {
                try installWorkspace(current, preservingPrevious: true)
            } else {
                let saved = try readBaseline()
                // The pair can resume after adoption if the selected profiles and the role
                // copies have stayed in sync. Separate solo changes require an explicit archive.
                if saved != current.baseline {
                    try checkCartridges(saved, current: current.baseline)
                    guard let results = try? readRoleSaves(baseline: saved),
                          isAlreadySelected(current, results: results) else { throw staleBaseline }
                    try JSONEncoder().encode(current.baseline).write(to: baselineFile, options: .atomic)
                }
            }
        } else {
            try installWorkspace(current, preservingPrevious: false)
        }
        return workLock
    }

    // New profiles are invisible to normal play until the caller publishes both IDs.
    func withAdoptableProfiles(_ publish: (DSDownloadPlayAdoption) throws -> Void) throws {
        let workLock = try lockWorkspace()
        defer { withExtendedLifetime(workLock) {} }
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw StudioError("还没有这组 DS 下载游玩存档。")
        }
        let roleLocks = try lockRoles()
        let soloLocks = try lockSoloSaves()
        defer { withExtendedLifetime((roleLocks, soloLocks)) {} }
        let original = try readBaseline()
        let current = try captureSoloSaves()
        try checkCartridges(original, current: current.baseline)
        if current.baseline != original {
            if let results = try? readRoleSaves(baseline: original), isAlreadySelected(current, results: results) {
                throw StudioError("这两份存档已设为单人游玩的进度。")
            }
            throw staleBaseline
        }
        let results = try readRoleSaves(baseline: original)
        guard zip(original, results).contains(where: { saved, result in saved.save != Digest(result) }) else {
            throw StudioError("还未发现游戏内存档的变化。请在游戏内完成操作并保存后再采用这两份存档。")
        }

        let profile = UUID()
        var newDirectories: [URL] = []
        var published = false
        defer {
            if !published {
                for directory in newDirectories { try? FileManager.default.removeItem(at: directory) }
            }
        }
        for (originalGame, result) in zip(games, results) {
            var game = originalGame
            game.dsSaveProfile = profile
            let target = paths.dsBatteryDirectory(game)
            try makeDirectory(target.deletingLastPathComponent())
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            newDirectories.append(target)
            try result.write(to: paths.dsBatteryURL(game), options: .atomic)
        }
        try publish(DSDownloadPlayAdoption(sourceID: source.id, profile: profile,
                                          previousHostProfile: host.dsSaveProfile,
                                          previousSourceProfile: source.dsSaveProfile,
                                          previousHostHadSave: current.data[0] != nil,
                                          previousSourceHadSave: current.data[1] != nil,
                                          date: Date(), previousHostROM: original[0].cartridge.sha256,
                                          previousSourceROM: original[1].cartridge.sha256))
        published = true
    }

    func withSelectableProfiles(_ selection: DSDownloadPlaySelection, adoption: DSDownloadPlayAdoption,
                                _ publish: () throws -> Void) throws {
        let workLock = try lockWorkspace()
        let soloLocks = try lockSoloSaves()
        defer { withExtendedLifetime((workLock, soloLocks)) {} }
        for (game, recorded) in [(host, adoption.previousHostROM), (source, adoption.previousSourceROM)] {
            if let recorded, try Digest(Data(contentsOf: game.url, options: .mappedIfSafe)).sha256 != recorded {
                throw StudioError("「\(game.title)」的卡带文件已变更，请选回迁移时使用的卡带。")
            }
        }
        let profiles = adoption.profiles(for: selection)
        let hostRequiresSave = selection == .migrated || adoption.previousHostHadSave
        let sourceRequiresSave = selection == .migrated || adoption.previousSourceHadSave
        for (original, profile, requiresSave) in [(host, profiles.host, hostRequiresSave),
                                                  (source, profiles.source, sourceRequiresSave)] {
            var game = original
            game.dsSaveProfile = profile
            if try readBattery(paths.dsBatteryURL(game)) == nil, requiresSave || profile != nil {
                throw StudioError("找不到「\(game.title)」对应的存档。")
            }
        }
        try publish()
    }

    private var staleBaseline: StudioError {
        StudioError("这组会话开始后，单人存档已变更。两份迁移存档仍保留，可选择归档并从当前进度开始新一组。")
    }

    private static func role(_ number: Int, in directory: URL) -> URL {
        directory.appending(path: "Player \(number)", directoryHint: .isDirectory)
    }

    func lockWorkspace() throws -> SaveProfileAccess {
        guard host.platform == .ds, source.platform == .ds, host.id != source.id else {
            throw StudioError("请选择两款不同的 DS 游戏作为主机和接收端。")
        }
        try makeDirectory(lockDirectory)
        return try SaveProfileAccess(lockDirectory)
    }

    private func lockSoloSaves() throws -> [SaveProfileAccess] {
        try games.map(paths.gameDirectory).sorted(by: { $0.path < $1.path }).map { location in
            try makeDirectory(location)
            return try SaveProfileAccess(location)
        }
    }

    private func lockRoles() throws -> [SaveProfileAccess] {
        try [SaveProfileAccess(role(1)), SaveProfileAccess(role(2))]
    }

    private func captureSoloSaves() throws -> CapturedSaves {
        let batteries = try games.map { game in
            let save = try readBattery(paths.dsBatteryURL(game))
            guard save != nil || game.dsSaveProfile == nil else {
                throw StudioError("找不到「\(game.title)」当前选用的单人存档。")
            }
            return save
        }
        let baseline = try zip(games, batteries).map { game, battery in
            let rom = try Data(contentsOf: game.url, options: .mappedIfSafe)
            return Baseline(gameID: game.id, cartridge: Digest(rom), profile: game.dsSaveProfile,
                            save: battery.map(Digest.init))
        }
        return CapturedSaves(baseline: baseline, data: batteries)
    }

    private func checkCartridges(_ saved: [Baseline], current: [Baseline]) throws {
        guard zip(saved, current).allSatisfy({ $0.gameID == $1.gameID && $0.cartridge == $1.cartridge }) else {
            throw StudioError("当前卡带与本次迁移所用的文件不同。两份迁移存档仍保留。")
        }
    }

    private func isAlreadySelected(_ current: CapturedSaves, results: [Data]) -> Bool {
        let profile = current.baseline[0].profile
        return profile != nil && profile == current.baseline[1].profile &&
            zip(current.data, results).allSatisfy { $0 == $1 }
    }

    private func installWorkspace(_ capture: CapturedSaves, preservingPrevious: Bool) throws {
        let archive = root.appending(path: "Archive/\(source.id.uuidString)", directoryHint: .isDirectory)
        try makeDirectory(archive)
        let stage = archive.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try makeDirectory(stage)
        var installed = false
        defer { if !installed { try? FileManager.default.removeItem(at: stage) } }
        for (index, battery) in capture.data.enumerated() {
            let location = Self.role(index + 1, in: stage)
            try makeDirectory(location)
            if let battery { try battery.write(to: location.appending(path: "Game.sav")) }
        }
        try JSONEncoder().encode(capture.baseline).write(to: stage.appending(path: "Baseline.json"))
        // The swap archives all old files and publishes both new roles in one directory change.
        let operation = preservingPrevious ? RENAME_SWAP : RENAME_EXCL
        guard renamex_np(stage.path, directory.path, UInt32(operation)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        installed = true
    }

    private func readBaseline() throws -> [Baseline] {
        let baseline = try JSONDecoder().decode([Baseline].self, from: Data(contentsOf: baselineFile))
        guard baseline.count == games.count else { throw StudioError("两份迁移存档的记录不完整。") }
        return baseline
    }

    private func readRoleSaves(baseline: [Baseline]) throws -> [Data] {
        try baseline.enumerated().map { index, entry in
            guard let data = try readBattery(role(index + 1).appending(path: "Game.sav")) else {
                throw StudioError("还没有「\(games[index].title)」的迁移存档。请先完成游戏内保存。")
            }
            guard entry.save.map({ $0.size == data.count }) ?? true else {
                throw StudioError("「\(games[index].title)」的迁移存档大小与原进度不一致。")
            }
            return data
        }
    }

    private func readBattery(_ url: URL) throws -> Data? {
        try Slot2PairedSaves.readBattery(url, platform: .ds)
    }

    private func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }
}
