import CryptoKit
import Darwin
import Foundation

enum Slot2SaveSelection: Equatable {
    case migrated, previous
}

struct Slot2PairSeed: Codable, Hashable {
    struct Digest: Codable, Hashable {
        let size: Int
        let sha256: String

        init(_ data: Data) {
            size = data.count
            sha256 = SHA256.hash(data: data).description
        }
    }

    let sourceID: UUID
    let dsProfile: UUID?
    let gbaProfile: UUID?
    let dsROM: String
    let gbaROM: String
    let dsSave: Digest?
    let gbaSave: Digest
    let gbaClock: Digest?

    var dsHadSave: Bool { dsSave != nil }
}

struct Slot2SaveAdoption: Codable, Hashable {
    let cartridgeID: UUID
    let profile: UUID
    let seed: Slot2PairSeed
    let date: Date

    func selection(host: Game, source: Game) -> Slot2SaveSelection? {
        guard host.platform == .ds, source.platform == .gba, source.id == seed.sourceID else { return nil }
        if host.dsSaveProfile == profile, source.classicSaveProfile == profile { return .migrated }
        if host.dsSaveProfile == seed.dsProfile, source.classicSaveProfile == seed.gbaProfile { return .previous }
        return nil
    }
}

struct Slot2PairedSaves {
    let paths: StudioPaths
    let host: Game
    let source: Game

    private struct Capture {
        let seed: Slot2PairSeed
        let ds: Data?
        let gba: Data
    }

    func withPreparedCartridge(_ publish: (Slot2Cartridge) throws -> Void) throws {
        let locks = try lockSoloRoots()
        defer { withExtendedLifetime(locks) {} }
        let current = try capture()
        let cartridge = Slot2Cartridge(id: UUID(), rom: source.url, hasSave: true, pair: current.seed)
        let folder = paths.slot2Directory(host, cartridge: cartridge)
        try createNewDirectory(folder)
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: folder) } }
        if let ds = current.ds {
            try ds.write(to: paths.slot2DSSave(host, cartridge: cartridge), options: .atomic)
        }
        try Self.writeCartridgeSave(current.gba, paths: paths, host: host, cartridge: cartridge)
        try publish(cartridge)
        published = true
    }

    func withAdoption(cartridge: Slot2Cartridge, _ publish: (Slot2SaveAdoption) throws -> Void) throws {
        guard host.slot2 == cartridge, cartridge.hasSave, let seed = cartridge.pair, seed.sourceID == source.id,
              cartridge.rom.standardizedFileURL == source.url.standardizedFileURL else {
            throw StudioError("找不到这组双卡迁移所用的 GBA 游戏。")
        }
        let locks = try lockSoloRoots()
        defer { withExtendedLifetime(locks) {} }
        guard try capture().seed == seed else {
            throw StudioError("开始双卡迁移后，卡带或单人存档已变更。双卡工作副本仍然保留。")
        }

        let dsURL = paths.slot2DSSave(host, cartridge: cartridge)
        let gbaURL = paths.slot2Save(host, cartridge: cartridge)
        guard let ds = try Self.readBattery(dsURL, platform: .ds), let gba = try Self.readBattery(gbaURL, platform: .gba) else {
            throw StudioError("两份双卡存档尚未写好。请在游戏内保存后退出。")
        }
        let clock = try Self.readCartridgeClock(paths: paths, host: host, cartridge: cartridge)
        let dsDigest = Slot2PairSeed.Digest(ds)
        let gbaDigest = Slot2PairSeed.Digest(gba)
        guard gbaDigest.size == seed.gbaSave.size, seed.dsSave.map({ $0.size == dsDigest.size }) ?? true else {
            throw StudioError("双卡存档大小与原卡带存档不一致。")
        }
        guard clock.map(Slot2PairSeed.Digest.init) == seed.gbaClock else {
            throw StudioError("双卡工作副本中的 GBA 时钟数据已变更。")
        }
        guard dsDigest != seed.dsSave, gbaDigest != seed.gbaSave,
              seed.dsHadSave || (!ds.allSatisfy({ $0 == 0 }) && !ds.allSatisfy({ $0 == 0xff })) else {
            throw StudioError("还未发现两张卡带都写入了新进度。请完成迁移并在游戏内保存。")
        }

        let profile = UUID()
        var dsGame = host
        var gbaGame = source
        dsGame.dsSaveProfile = profile
        gbaGame.classicSaveProfile = profile
        var staged: [URL] = []
        var published = false
        defer {
            if !published {
                for folder in staged { try? FileManager.default.removeItem(at: folder) }
            }
        }
        for (directory, output, data) in [
            (paths.dsBatteryDirectory(dsGame), paths.dsBatteryURL(dsGame), ds),
            (paths.classicBatteryDirectory(gbaGame), paths.classicBatteryURL(gbaGame), ClassicBattery.gbaSave(gba, clock: clock))
        ] {
            try createNewDirectory(directory)
            staged.append(directory)
            try data.write(to: output, options: .atomic)
        }
        try publish(Slot2SaveAdoption(cartridgeID: cartridge.id, profile: profile, seed: seed, date: Date()))
        published = true
    }

    func withSelection(_ selection: Slot2SaveSelection, adoption: Slot2SaveAdoption,
                       _ publish: () throws -> Void) throws {
        guard adoption.selection(host: host, source: source) != nil else {
            throw StudioError("这组双卡存档已不对应当前两款游戏的进度。")
        }
        let locks = try lockSoloRoots()
        defer { withExtendedLifetime(locks) {} }
        let seed = adoption.seed
        try verifyCartridges(seed)
        var dsGame = host
        var gbaGame = source
        dsGame.dsSaveProfile = selection == .migrated ? adoption.profile : seed.dsProfile
        gbaGame.classicSaveProfile = selection == .migrated ? adoption.profile : seed.gbaProfile
        let ds = try Self.readBattery(paths.dsBatteryURL(dsGame), platform: .ds)
        let gba = try Self.readBattery(paths.classicBatteryURL(gbaGame), platform: .gba)
        // Standalone mGBA can settle on a smaller supported save format after play.
        guard (ds != nil || (selection == .previous && !seed.dsHadSave && seed.dsProfile == nil)),
              gba != nil,
              seed.dsSave.map({ ds?.count == $0.size }) ?? true else {
            throw StudioError("找不到可用于切换的两份卡带存档，或存档大小已变更。")
        }
        try publish()
    }

    func verifyCartridges(_ seed: Slot2PairSeed) throws {
        guard try Self.fingerprint(host.url) == seed.dsROM, try Self.fingerprint(source.url) == seed.gbaROM else {
            throw StudioError("双卡迁移所用的卡带文件已变更，请选回当时使用的卡带。")
        }
    }

    private func capture() throws -> Capture {
        let ds = try Self.readBattery(paths.dsBatteryURL(host), platform: .ds)
        guard ds != nil || host.dsSaveProfile == nil else {
            throw StudioError("找不到「\(host.title)」当前选用的 DS 存档。")
        }
        guard let gba = try Self.readBattery(paths.classicBatteryURL(source), platform: .gba) else {
            throw StudioError("没有「\(source.title)」的 GBA 游戏内存档。请先在 GBA 游戏内保存。")
        }
        let clock = ClassicBattery.gbaClock(in: gba)
        let flash = clock == nil ? gba : Data(gba.prefix(ClassicBattery.gbaLinkSize))
        let seed = Slot2PairSeed(sourceID: source.id, dsProfile: host.dsSaveProfile, gbaProfile: source.classicSaveProfile,
                                 dsROM: try Self.fingerprint(host.url), gbaROM: try Self.fingerprint(source.url),
                                 dsSave: ds.map(Slot2PairSeed.Digest.init), gbaSave: Slot2PairSeed.Digest(flash),
                                 gbaClock: clock.map(Slot2PairSeed.Digest.init))
        return Capture(seed: seed, ds: ds, gba: gba)
    }

    private func lockSoloRoots() throws -> [SaveProfileAccess] {
        guard host.platform == .ds, source.platform == .gba, host.id != source.id else {
            throw StudioError("请选择两款不同的游戏作为 DS 接收端和 GBA 来源。")
        }
        return try [host, source].map(paths.gameDirectory).sorted { $0.path < $1.path }.map { root in
            try makeDirectory(root)
            return try SaveProfileAccess(root)
        }
    }

    static func readBattery(_ url: URL, platform: Platform) throws -> Data? {
        try readSave(url) { count in
            if platform == .ds { return DSDownloadPlaySaves.batterySizes.contains(count) }
            return ClassicBattery.isNativeGBALength(count) || count == ClassicBattery.gbaClockedSize
        }
    }

    static func writeCartridgeSave(_ bytes: Data, paths: StudioPaths, host: Game, cartridge: Slot2Cartridge) throws {
        let save = paths.slot2Save(host, cartridge: cartridge)
        if let clock = ClassicBattery.gbaClock(in: bytes) {
            let clockURL = paths.slot2Clock(host, cartridge: cartridge)
            let previous = try readCartridgeClock(paths: paths, host: host, cartridge: cartridge)
            guard previous == nil || previous == clock else { throw StudioError("GBA 卡带的时钟数据已变更。") }
            if previous == nil { try clock.write(to: clockURL, options: .atomic) }
            try Data(bytes.prefix(ClassicBattery.gbaLinkSize)).write(to: save, options: .atomic)
        } else {
            try bytes.write(to: save, options: .atomic)
        }
    }

    static func prepareCartridgeSave(paths: StudioPaths, host: Game, cartridge: Slot2Cartridge) throws {
        let save = paths.slot2Save(host, cartridge: cartridge)
        let size = try save.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard size == ClassicBattery.gbaClockedSize, let bytes = try readBattery(save, platform: .gba) else { return }
        try writeCartridgeSave(bytes, paths: paths, host: host, cartridge: cartridge)
    }

    static func exportCartridgeSave(paths: StudioPaths, host: Game, cartridge: Slot2Cartridge) throws -> Data {
        let access = try SaveProfileAccess(paths.gameDirectory(host))
        defer { withExtendedLifetime(access) {} }
        let clock = try readCartridgeClock(paths: paths, host: host, cartridge: cartridge)
        let url = paths.slot2Save(host, cartridge: cartridge)
        guard let bytes = try readSave(url, accepts: { (1...1_048_576).contains($0) }) else {
            throw StudioError("找不到 GBA 卡带存档。")
        }
        if let clock {
            if ClassicBattery.gbaClock(in: bytes) == clock { return bytes }
            guard bytes.count == ClassicBattery.gbaLinkSize else { throw StudioError("GBA 卡带存档大小不匹配。") }
        }
        return ClassicBattery.gbaSave(bytes, clock: clock)
    }

    private static func readCartridgeClock(paths: StudioPaths, host: Game, cartridge: Slot2Cartridge) throws -> Data? {
        try readSave(paths.slot2Clock(host, cartridge: cartridge), accepts: { $0 == ClassicBattery.gbaClockSize })
    }

    private static func readSave(_ url: URL, accepts: (Int) -> Bool) throws -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if descriptor < 0, errno == ENOENT { return nil }
        let invalid = StudioError("存档「\(url.lastPathComponent)」无效或无法读取。")
        guard descriptor >= 0 else { throw invalid }
        let reader = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? reader.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw invalid }
        let count = Int(info.st_size)
        guard accepts(count), let bytes = try reader.read(upToCount: count), bytes.count == count,
              isUnchanged(descriptor, since: info) else { throw invalid }
        return bytes
    }

    static func fingerprint(_ url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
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
        guard Self.isUnchanged(descriptor, since: info) else { throw invalid }
        return hash.finalize().description
    }

    private static func isUnchanged(_ descriptor: Int32, since before: stat) -> Bool {
        var after = stat()
        return fstat(descriptor, &after) == 0 && after.st_size == before.st_size
            && after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec
            && after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec
            && after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec
            && after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec
    }

    private func createNewDirectory(_ url: URL) throws {
        try makeDirectory(url.deletingLastPathComponent())
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    private func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw StudioError("找不到有效的双卡存档目录。")
        }
    }
}
