import Darwin
import Foundation

struct DSLinkSaveBaseline: Codable {
    struct Player: Codable {
        let gameID: UUID
        let romSHA256: String
        var saveSize: Int?
    }

    let players: [Player]

    static func capture(games: [Game], batteries: [Data?]) throws -> Self {
        guard games.count == 2, batteries.count == 2, games.allSatisfy({ $0.platform == .ds }) else {
            throw StudioError("请选择两位 DS 联机玩家。")
        }
        let first = try Slot2PairedSaves.fingerprint(games[0].url)
        let second = games[0].id == games[1].id ? first : try Slot2PairedSaves.fingerprint(games[1].url)
        let players = zip(games, zip([first, second], batteries)).map { game, seed in
            Player(gameID: game.id, romSHA256: seed.0, saveSize: seed.1?.count)
        }
        return Self(players: players)
    }

    func expectedSize(for role: Int) -> Int? {
        guard role > 0, role <= players.count else { return nil }
        return players[role - 1].saveSize
    }

    func verify(first: Game, second: Game) throws {
        guard players.map(\.gameID) == [first.id, second.id] else { throw Self.invalid }
        let current = try Self.capture(games: [first, second], batteries: [nil, nil])
        guard zip(players, current.players).allSatisfy({ $0.romSHA256 == $1.romSHA256 }) else {
            throw StudioError("联机所用的卡带文件已变更。请选择原卡带，或从当前单人存档开始新一轮。")
        }
    }

    private static let name = "Baseline.json"
    private static let invalid = StudioError("DS 联机存档的玩家记录不完整或无效。")

    func write(in directory: URL) throws {
        try JSONEncoder().encode(self).write(to: directory.appending(path: Self.name), options: .atomic)
    }

    static func read(in directory: URL) throws -> Self? {
        let url = directory.appending(path: name)
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if descriptor < 0, errno == ENOENT { return nil }
        guard descriptor >= 0 else { throw invalid }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var information = stat()
        guard fstat(descriptor, &information) == 0, information.st_mode & S_IFMT == S_IFREG,
              (1...4_096).contains(information.st_size),
              let bytes = try file.read(upToCount: Int(information.st_size)), bytes.count == information.st_size,
              let baseline = try? JSONDecoder().decode(Self.self, from: bytes), baseline.players.count == 2,
              baseline.players.allSatisfy({ player in player.saveSize.map(validSize) ?? true }) else {
            throw invalid
        }
        return baseline
    }

    static func recordSaveSizes(_ sizes: [Int], in directory: URL) throws {
        guard sizes.count == 2, sizes.allSatisfy(validSize), let baseline = try read(in: directory) else {
            throw invalid
        }
        let players = try zip(baseline.players, sizes).map { original, size in
            guard original.saveSize == nil || original.saveSize == size else {
                throw StudioError("DS 内核的卡带存档大小与联机时使用的资料不一致。")
            }
            return Player(gameID: original.gameID, romSHA256: original.romSHA256, saveSize: size)
        }
        if baseline.players.map(\.saveSize) != players.map(\.saveSize) { try Self(players: players).write(in: directory) }
    }

    private static func validSize(_ size: Int) -> Bool {
        size == 0 || DSDownloadPlaySaves.batterySizes.contains(size)
    }
}

struct DSLinkSaveAdoption: Codable, Hashable, Identifiable {
    struct Participant: Codable, Hashable {
        let gameID: UUID
        let side: CableSaveSide
        let previousProfile: UUID?
        let previousHadSave: Bool
        let romSHA256: String
        let saveSize: Int
    }

    let opponentID: UUID
    let profile: UUID
    let date: Date
    let participants: [Participant]

    var id: UUID { profile }

    func selection(first: Game, second: Game) -> CableSaveSelection? {
        guard first.platform == .ds, second.platform == .ds, opponentID == second.id,
              !participants.isEmpty, Set(participants.map(\.side)).count == participants.count,
              Set(participants.map(\.gameID)).count == participants.count else { return nil }
        let matching = participants.map { ($0, $0.side == .player1 ? first : second) }
        guard matching.allSatisfy({ $0.gameID == $1.id }) else { return nil }
        if matching.allSatisfy({ $1.dsSaveProfile == profile }) { return .adopted }
        if matching.allSatisfy({ $1.dsSaveProfile == $0.previousProfile }) { return .previous }
        return nil
    }
}

struct DSLinkSoloSaves {
    let paths: StudioPaths
    let first: Game
    let second: Game

    private var workspace: DSLinkSaveProfiles { DSLinkSaveProfiles(paths: paths, first: first, second: second) }

    func withAdoptableProfiles(sides: [CableSaveSide], _ publish: (DSLinkSaveAdoption) throws -> Void) throws {
        let ordered = sides.sorted(by: { $0.rawValue < $1.rawValue })
        guard !ordered.isEmpty, Set(ordered).count == ordered.count else {
            throw StudioError("请选择要采用存档的 DS 联机玩家。")
        }
        guard ordered.count == 1 || first.id != second.id else {
            throw StudioError("同一个游戏条目只能采用一位玩家的联机存档。")
        }

        let pairLock = try workspace.lockWorkspace()
        let round = try workspace.selectedDirectory()
        let roleLocks = try workspace.lockRoles(in: round)
        let soloLocks = try lockSoloSaves(ordered)
        defer { withExtendedLifetime((pairLock, roleLocks, soloLocks)) {} }
        guard let baseline = try DSLinkSaveBaseline.read(in: round) else {
            throw StudioError("请先打开并退出这组 DS 联机，确认两位玩家使用的卡带和存档大小。")
        }
        try baseline.verify(first: first, second: second)
        let results = try ordered.map { side in
            let game = game(for: side)
            try requireSoloProfile(game)
            let role = workspace.role(side.rawValue, in: round)
            guard let linked = try readBattery(role.appending(path: "Game.sav")) else {
                throw StudioError("没有玩家 \(side.rawValue) 的联机存档。请在游戏内保存并退出联机。")
            }
            let previous = try readBattery(paths.dsBatteryURL(game))
            guard let expectedSize = baseline.expectedSize(for: side.rawValue), linked.count == expectedSize,
                  previous.map({ $0.count == expectedSize }) ?? true else {
                throw StudioError("「\(game.title)」的联机存档与卡带所需的存档大小不符。")
            }
            guard previous != nil || game.dsSaveProfile == nil else {
                throw StudioError("找不到「\(game.title)」当前选用的单人存档。")
            }
            let participant = DSLinkSaveAdoption.Participant(
                gameID: game.id, side: side, previousProfile: game.dsSaveProfile, previousHadSave: previous != nil,
                romSHA256: baseline.players[side.rawValue - 1].romSHA256, saveSize: linked.count)
            if previous == nil, linked.allSatisfy({ $0 == 0 }) || linked.allSatisfy({ $0 == 0xff }) {
                throw StudioError("玩家 \(side.rawValue) 尚未在游戏内保存新的联机进度。")
            }
            return (game: game, participant: participant, bytes: linked, changed: previous != linked)
        }
        guard results.contains(where: \.changed) else {
            throw StudioError("请在游戏内保存新的联机进度，再退出联机并采用存档。")
        }

        let profile = UUID()
        var staged: [URL] = []
        var published = false
        defer {
            if !published {
                for folder in staged { try? FileManager.default.removeItem(at: folder) }
            }
        }
        for result in results {
            var game = result.game
            game.dsSaveProfile = profile
            let directory = paths.dsBatteryDirectory(game)
            try makeDirectory(directory.deletingLastPathComponent(), intermediate: true)
            try makeDirectory(directory, intermediate: false)
            staged.append(directory)
            try result.bytes.write(to: paths.dsBatteryURL(game), options: .atomic)
        }
        try publish(DSLinkSaveAdoption(opponentID: second.id, profile: profile, date: .now,
                                       participants: results.map(\.participant)))
        published = true
    }

    func withSelection(_ target: CableSaveSelection, adoption: DSLinkSaveAdoption, _ publish: () throws -> Void) throws {
        guard adoption.selection(first: first, second: second) != nil else {
            throw StudioError("当前的单人存档已变更。请选择与当前进度对应的联机记录。")
        }
        let pairLock = try workspace.lockWorkspace()
        let soloLocks = try lockSoloSaves(adoption.participants.map(\.side))
        defer { withExtendedLifetime((pairLock, soloLocks)) {} }
        for participant in adoption.participants {
            var game = game(for: participant.side)
            try requireSoloProfile(game)
            guard try Slot2PairedSaves.fingerprint(game.url) == participant.romSHA256 else {
                throw StudioError("「\(game.title)」的卡带文件已变更。两套游戏进度仍然保留。")
            }
            game.dsSaveProfile = target == .adopted ? adoption.profile : participant.previousProfile
            let requiresSave = target == .adopted || participant.previousHadSave || game.dsSaveProfile != nil
            if let battery = try readBattery(paths.dsBatteryURL(game)) {
                guard battery.count == participant.saveSize else { throw StudioError("存档大小与联机记录不一致。") }
            } else if requiresSave {
                throw StudioError("找不到「\(game.title)」对应的存档。")
            }
        }
        try publish()
    }

    private func game(for side: CableSaveSide) -> Game { side == .player1 ? first : second }

    private func requireSoloProfile(_ game: Game) throws {
        guard game.slot2?.pair == nil else {
            throw StudioError("请先采用或结束「\(game.title)」的 GBA 双卡迁移，再切换 DS 单人存档。")
        }
    }

    private func lockSoloSaves(_ sides: [CableSaveSide]) throws -> [SaveProfileAccess] {
        let roots = Set(sides.map { paths.gameDirectory(game(for: $0)) })
        return try roots.sorted(by: { $0.path < $1.path }).map { root in
            try makeDirectory(root, intermediate: true)
            return try SaveProfileAccess(root)
        }
    }

    private func readBattery(_ url: URL) throws -> Data? { try Slot2PairedSaves.readBattery(url, platform: .ds) }

    private func makeDirectory(_ url: URL, intermediate: Bool) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: intermediate,
                                                attributes: [.posixPermissions: 0o700])
        var information = stat()
        guard lstat(url.path, &information) == 0, information.st_mode & S_IFMT == S_IFDIR else {
            throw StudioError("找不到有效的 DS 存档目录。")
        }
    }
}
