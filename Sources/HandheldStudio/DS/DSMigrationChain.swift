import Foundation

struct DSMigrationChain {
    let host: Game
    let source: Game
    let gba: Game
    let download: DSDownloadPlayAdoption
    let slot2: Slot2SaveAdoption

    init?(host: Game, source: Game, gba: Game, download: DSDownloadPlayAdoption, slot2: Slot2SaveAdoption) {
        guard host.platform == .ds, source.platform == .ds, gba.platform == .gba,
              Set([host.id, source.id, gba.id]).count == 3,
              download.sourceID == source.id, slot2.seed.sourceID == gba.id,
              download.previousSourceProfile == slot2.profile,
              download.previousSourceROM.map({ Self.hexDigest($0) == Self.hexDigest(slot2.seed.dsROM) }) ?? true,
              host.dsDownloadPlayAdoptions?.contains(download) == true,
              source.slot2SaveAdoptions?.contains(slot2) == true else { return nil }
        self.host = host
        self.source = source
        self.gba = gba
        self.download = download
        self.slot2 = slot2
    }

    var selection: DSDownloadPlaySelection? {
        let selected = (host.dsSaveProfile, source.dsSaveProfile, gba.classicSaveProfile)
        if selected == profiles(for: .migrated) { return .migrated }
        if selected == profiles(for: .previous) { return .previous }
        return nil
    }

    func profiles(for selection: DSDownloadPlaySelection) -> (host: UUID?, source: UUID?, gba: UUID?) {
        switch selection {
        case .migrated: (download.profile, download.profile, slot2.profile)
        case .previous: (download.previousHostProfile, slot2.seed.dsProfile, slot2.seed.gbaProfile)
        }
    }

    func withSelection(_ target: DSDownloadPlaySelection, paths: StudioPaths,
                       _ publish: () throws -> Void) throws {
        guard selection != nil else { throw StudioError("当前三款游戏的进度不对应这条迁移记录。") }

        let workspace = try DSDownloadPlaySaves(paths: paths, host: host, source: source).lockWorkspace()
        let roots = [host, source, gba].map(paths.gameDirectory).sorted { $0.path < $1.path }
        let soloLocks = try roots.map { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            return try SaveProfileAccess(directory)
        }
        defer { withExtendedLifetime((workspace, soloLocks)) {} }

        let slotFiles = Slot2PairedSaves(paths: paths, host: source, source: gba)
        try slotFiles.verifyCartridges(slot2.seed)
        if let expected = download.previousHostROM {
            let actual = try Slot2PairedSaves.fingerprint(host.url)
            guard Self.hexDigest(actual) == Self.hexDigest(expected) else {
                throw StudioError("下载游玩的目标卡带文件已变更，迁移存档仍然保留。")
            }
        }

        let desired = profiles(for: target)
        var dsHost = host
        var dsSource = source
        var gbaGame = gba
        dsHost.dsSaveProfile = desired.host
        dsSource.dsSaveProfile = desired.source
        gbaGame.classicSaveProfile = desired.gba
        let hostSave = try Slot2PairedSaves.readBattery(paths.dsBatteryURL(dsHost), platform: .ds)
        let sourceSave = try Slot2PairedSaves.readBattery(paths.dsBatteryURL(dsSource), platform: .ds)
        let gbaSave = try Slot2PairedSaves.readBattery(paths.classicBatteryURL(gbaGame), platform: .gba)
        let hostCanBeEmpty = target == .previous && !download.previousHostHadSave && desired.host == nil
        let sourceCanBeEmpty = target == .previous && !slot2.seed.dsHadSave && desired.source == nil
        // mGBA may have saved to a smaller supported battery format during later solo play.
        guard hostSave != nil || hostCanBeEmpty, sourceSave != nil || sourceCanBeEmpty, gbaSave != nil,
              slot2.seed.dsSave.map({ sourceSave?.count == $0.size }) ?? true else {
            throw StudioError("找不到这条迁移记录所需的存档，或存档大小已变更。")
        }
        try publish()
    }

    private static func hexDigest(_ value: String) -> String {
        // CryptoKit describes a SHA-256 digest with a textual prefix. Older call sites also store raw hex.
        let prefix = "sha256 digest: "
        let normalized = value.lowercased()
        return normalized.hasPrefix(prefix) ? String(normalized.dropFirst(prefix.count)) : normalized
    }
}
