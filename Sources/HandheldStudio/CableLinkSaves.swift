import CryptoKit
import Darwin
import Foundation

enum CableSaveSide: Int, Codable, Hashable {
    case player1 = 1, player2 = 2
}

enum CableSaveSelection: Equatable {
    case adopted, previous
}

struct CableSaveAdoption: Codable, Hashable {
    struct Participant: Codable, Hashable {
        let gameID: UUID
        let side: CableSaveSide
        let previousProfile: UUID?
        let previousHadSave: Bool
        let romSHA256: String
    }

    let opponentID: UUID
    let profile: UUID
    let participants: [Participant]

    func selection(first: Game, second: Game) -> CableSaveSelection? {
        guard second.id == opponentID, !participants.isEmpty,
              Set(participants.map(\.side)).count == participants.count,
              Set(participants.map(\.gameID)).count == participants.count else { return nil }
        let matching = participants.map { participant in
            (participant, participant.side == .player1 ? first : second)
        }
        guard matching.allSatisfy({ $0.0.gameID == $0.1.id }) else { return nil }
        if matching.allSatisfy({ $0.1.classicSaveProfile == profile }) { return .adopted }
        if matching.allSatisfy({ $0.1.classicSaveProfile == $0.0.previousProfile }) { return .previous }
        return nil
    }
}

struct CableLinkSaves {
    let paths: StudioPaths
    let cable: LinkCable
    let first: Game
    let second: Game

    private var maximumSaveBytes: Int {
        cable == .gameBoyAdvance ? ClassicBattery.gbaClockedSize : ClassicBattery.gbaLinkSize
    }
    private var directory: URL { paths.linkDirectory(cable, first, with: second) }

    func hasSave(_ side: CableSaveSide) -> Bool {
        var info = stat()
        return lstat(saveURL(side).path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
            && info.st_size > 0 && info.st_size <= maximumSaveBytes
    }

    func withAdoptableProfiles(sides: [CableSaveSide], expectedSizes: [CableSaveSide: Int],
                               _ publish: (CableSaveAdoption) throws -> Void) throws {
        let ordered = sides.sorted { $0.rawValue < $1.rawValue }
        guard !ordered.isEmpty, Set(ordered).count == ordered.count,
              ordered.count == 1 || first.id != second.id else {
            throw StudioError("同一个游戏条目只能采用一位玩家的联机存档。")
        }
        let locks = try lock(ordered, needsWorkspace: true)
        defer { withExtendedLifetime(locks) {} }

        let now = Date.now
        let results = try ordered.map { side in
            let game = game(for: side)
            if cable == .gameBoy { try GameBoyBatteryImport.recover(for: game, paths: paths) }
            guard let linked = try readSave(saveURL(side)) else {
                throw StudioError("没有玩家 \(side.rawValue) 的联机存档。请在游戏内保存后退出联机。")
            }
            let previous = try readSave(paths.classicBatteryURL(game))
            guard previous != nil || game.classicSaveProfile == nil else {
                throw StudioError("找不到「\(game.title)」当前选用的单人存档。")
            }
            guard var expected = expectedSizes[side], (1...ClassicBattery.gbaLinkSize).contains(expected) else {
                throw StudioError("无法确认「\(game.title)」所需的存档大小。")
            }
            if game.platform == .gba, expected == ClassicBattery.gbaLinkSize,
               let count = previous?.count, ClassicBattery.isNativeGBALength(count) {
                expected = count
            }
            guard let payload = ClassicBattery.normalize(linked, platform: game.platform, expectedSize: expected) else {
                throw StudioError("「\(game.title)」的联机存档与单人内核不匹配。")
            }
            let gbaClock = game.platform == .gba
                ? ClassicBattery.gbaClock(in: linked) ?? previous.flatMap(ClassicBattery.gbaClock(in:)) : nil
            let normalized = ClassicBattery.gbaSave(payload, clock: gbaClock)
            let participant = CableSaveAdoption.Participant(gameID: game.id, side: side,
                previousProfile: game.classicSaveProfile, previousHadSave: previous != nil,
                romSHA256: try fingerprint(game.url))
            let clock = try adoptableClock(for: game, side: side, now: now)
            return (game: game, participant: participant, bytes: normalized, clock: clock.bytes,
                    changed: normalized != previous || clock.changed)
        }
        guard results.contains(where: \.changed) else {
            throw StudioError("联机存档和当前单人存档相同。请确认游戏已经保存了新进度。")
        }

        let profile = UUID()
        var newDirectories: [URL] = []
        var published = false
        defer {
            if !published {
                for location in newDirectories { try? FileManager.default.removeItem(at: location) }
            }
        }
        // The library publishes every selected profile together after all copies are ready.
        for result in results {
            var game = result.game
            game.classicSaveProfile = profile
            let target = paths.classicBatteryDirectory(game)
            try makeDirectory(target.deletingLastPathComponent())
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            newDirectories.append(target)
            try result.bytes.write(to: paths.classicBatteryURL(game), options: .atomic)
            try result.clock?.write(to: paths.classicClockURL(game), options: .atomic)
        }
        try publish(CableSaveAdoption(opponentID: second.id, profile: profile, participants: results.map(\.participant)))
        published = true
    }

    func withSelectableProfiles(_ selection: CableSaveSelection, adoption: CableSaveAdoption,
                                _ publish: () throws -> Void) throws {
        guard adoption.selection(first: first, second: second) != nil else {
            throw StudioError("找不到可切换的联机存档记录。")
        }
        let locks = try lock(adoption.participants.map(\.side), needsWorkspace: false)
        defer { withExtendedLifetime(locks) {} }
        for participant in adoption.participants {
            var game = game(for: participant.side)
            guard try fingerprint(game.url) == participant.romSHA256 else {
                throw StudioError("「\(game.title)」的卡带文件已变更。两份进度仍然保留。")
            }
            game.classicSaveProfile = selection == .adopted ? adoption.profile : participant.previousProfile
            let needsSave = selection == .adopted || participant.previousHadSave || game.classicSaveProfile != nil
            if try readSave(paths.classicBatteryURL(game)) == nil, needsSave {
                throw StudioError("找不到「\(game.title)」对应的存档。")
            }
        }
        try publish()
    }

    private func game(for side: CableSaveSide) -> Game { side == .player1 ? first : second }

    private func saveURL(_ side: CableSaveSide) -> URL {
        directory.appending(path: "Player \(side.rawValue).sav")
    }

    private func adoptableClock(for game: Game, side: CableSaveSide, now: Date)
        throws -> (bytes: Data?, changed: Bool) {
        guard cable == .gameBoy, ClassicRTC.containsMBC3Timer(game.url) else { return (nil, false) }
        let target = paths.classicClockURL(game)
        let linked = saveURL(side).deletingPathExtension().appendingPathExtension("rtc")
        let current = try readSave(target)
        let previous = try current ?? (game.classicSaveProfile == nil ? nil : readSave(paths.classicClockURL(game, legacy: true)))
        if let bytes = try readSave(linked) {
            guard let converted = ClassicRTC.convert(bytes, from: .sameBoy, to: .mgba, now: now),
                  let live = ClassicRTC.convert(converted, from: .mgba, to: .sameBoy, now: now) else {
                throw StudioError("「\(game.title)」的联机时钟无法读取。")
            }
            let before = previous.flatMap { ClassicRTC.convert($0, from: .mgba, to: .sameBoy, now: now) }
            return (converted, before?.prefix(5) != live.prefix(5))
        }
        if let previous {
            guard ClassicRTC.convert(previous, from: .mgba, to: .mgba, now: now) != nil else {
                throw StudioError("「\(game.title)」的单人时钟无法读取。")
            }
            return (previous, false)
        }
        return (ClassicRTC.emptyMGBA(now: now), false)
    }

    private func lock(_ sides: [CableSaveSide], needsWorkspace: Bool) throws -> [SaveProfileAccess] {
        guard first.platform.cable == cable, second.platform.cable == cable else {
            throw StudioError("请选择使用同类联机方式的掌机游戏。")
        }
        if needsWorkspace {
            try requireDirectory(directory)
        } else {
            try makeDirectory(directory)
        }
        let workspace = try SaveProfileAccess(directory)
        let roots = Set(sides.map { paths.gameDirectory(game(for: $0)) }).sorted { $0.path < $1.path }
        return [workspace] + (try roots.map { location in
            try makeDirectory(location)
            return try SaveProfileAccess(location)
        })
    }

    private func readSave(_ url: URL) throws -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        let invalid = StudioError("存档「\(url.lastPathComponent)」无效或无法读取。")
        if descriptor < 0, errno == ENOENT { return nil }
        guard descriptor >= 0 else { throw invalid }
        let reader = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? reader.close() }
        var before = stat()
        guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size > 0, before.st_size <= maximumSaveBytes,
              let bytes = try reader.read(upToCount: Int(before.st_size)), bytes.count == before.st_size else {
            throw invalid
        }
        guard isUnchanged(descriptor, since: before) else { throw invalid }
        return bytes
    }

    private func fingerprint(_ url: URL) throws -> String {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let descriptor = open(url.resolvingSymlinksInPath().path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        let invalid = StudioError("无法读取卡带「\(url.lastPathComponent)」。")
        guard descriptor >= 0 else { throw invalid }
        let reader = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? reader.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { throw invalid }
        var remaining = UInt64(info.st_size)
        var hash = SHA256()
        while remaining > 0 {
            remaining -= try autoreleasepool {
                guard let chunk = try reader.read(upToCount: Int(min(remaining, 1024 * 1024))), !chunk.isEmpty else {
                    throw invalid
                }
                hash.update(data: chunk)
                return UInt64(chunk.count)
            }
        }
        guard isUnchanged(descriptor, since: info) else { throw invalid }
        return hash.finalize().description
    }

    private func isUnchanged(_ descriptor: Int32, since before: stat) -> Bool {
        var after = stat()
        return fstat(descriptor, &after) == 0 && after.st_size == before.st_size
            && after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec
            && after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec
            && after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec
            && after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec
    }

    private func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try requireDirectory(url)
    }

    private func requireDirectory(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw StudioError("找不到有效的联机或单人存档目录。")
        }
    }
}
