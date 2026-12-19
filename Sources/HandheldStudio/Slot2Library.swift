import Foundation

/// Coordinates Slot-2 workspaces and their references in the library archive.
struct Slot2Library {
    typealias Edit = (inout [Game]) throws -> Void

    enum Action: Sendable {
        case attach(rom: URL, save: URL?, host: Game)
        case attachManaged(source: Game, host: Game)
        case adopt(host: Game, source: Game)
        case select(Slot2SaveSelection, adoption: Slot2SaveAdoption, host: Game, source: Game)
        case eject(host: Game)
    }

    enum StaleSelection: Error, Equatable {
        case game, record
    }

    let paths: StudioPaths

    func perform(_ action: Action, publish: (Edit) throws -> Void) throws {
        switch action {
        case .attach(let rom, let save, let host):
            try attach(rom: rom, save: save, host: host, publish: publish)
        case .attachManaged(let source, let host):
            try requireWritableCore()
            try Slot2PairedSaves(paths: paths, host: host, source: source).withPreparedCartridge { cartridge in
                try publish { games in
                    let indices = try pairIndices(in: games, host: host, source: source)
                    games[indices.host].slot2 = cartridge
                }
            }
        case .adopt(let host, let source):
            try adopt(host: host, source: source, publish: publish)
        case .select(let selection, let adoption, let host, let source):
            try select(selection, adoption: adoption, host: host, source: source, publish: publish)
        case .eject(let host):
            try publish { games in
                let index = try hostIndex(in: games, matching: host)
                games[index].slot2 = nil
            }
        }
    }

    private func attach(rom: URL, save: URL?, host: Game, publish: (Edit) throws -> Void) throws {
        let romScoped = rom.startAccessingSecurityScopedResource()
        defer { if romScoped { rom.stopAccessingSecurityScopedResource() } }
        guard host.platform == .ds, rom.pathExtension.lowercased() == "gba",
              (try? rom.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw StudioError("请为 Nintendo DS 游戏选择一个 .gba 卡带文件。")
        }
        let cartridge = Slot2Cartridge(id: UUID(), rom: rom.standardizedFileURL, hasSave: save != nil)
        let update: Edit = { games in
            let index = try hostIndex(in: games, matching: host)
            games[index].slot2 = cartridge
        }
        guard let save else { return try publish(update) }

        try requireWritableCore()
        let saveScoped = save.startAccessingSecurityScopedResource()
        defer { if saveScoped { save.stopAccessingSecurityScopedResource() } }
        let size = try save.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard size.isRegularFile == true, let byteCount = size.fileSize, (1...1_048_576).contains(byteCount) else {
            throw StudioError("请选择有效的 GBA 存档文件。")
        }
        let bytes = try Data(contentsOf: save)
        guard bytes.count == byteCount else { throw StudioError("GBA 存档大小已变更，请重新选择。") }

        let root = paths.gameDirectory(host)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let access = try SaveProfileAccess(root)
        defer { withExtendedLifetime(access) {} }
        let folder = paths.slot2Directory(host, cartridge: cartridge)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: folder) } }
        try Slot2PairedSaves.writeCartridgeSave(bytes, paths: paths, host: host, cartridge: cartridge)
        try publish(update)
        committed = true
    }

    private func adopt(host: Game, source: Game, publish: (Edit) throws -> Void) throws {
        guard let cartridge = host.slot2, cartridge.pair?.sourceID == source.id else {
            throw StudioError("请先从游戏库插入带存档的 GBA 卡带。")
        }
        try Slot2PairedSaves(paths: paths, host: host, source: source).withAdoption(cartridge: cartridge) { adoption in
            try publish { games in
                let indices = try pairIndices(in: games, host: host, source: source)
                games[indices.host].dsSaveProfile = adoption.profile
                games[indices.source].classicSaveProfile = adoption.profile
                games[indices.host].slot2SaveAdoptions = (games[indices.host].slot2SaveAdoptions ?? []) + [adoption]
                games[indices.host].slot2 = nil
            }
        }
    }

    private func select(_ selection: Slot2SaveSelection, adoption: Slot2SaveAdoption, host: Game, source: Game,
                        publish: (Edit) throws -> Void) throws {
        guard let current = adoption.selection(host: host, source: source),
              host.slot2SaveAdoptions?.contains(adoption) == true else {
            throw StudioError("这组游戏的单人进度已变更。")
        }
        guard selection != current else { return }
        try Slot2PairedSaves(paths: paths, host: host, source: source).withSelection(selection, adoption: adoption) {
            try publish { games in
                let indices = try pairIndices(in: games, host: host, source: source)
                guard games[indices.host].slot2SaveAdoptions?.contains(adoption) == true else {
                    throw StaleSelection.record
                }
                games[indices.host].dsSaveProfile = selection == .migrated ? adoption.profile : adoption.seed.dsProfile
                games[indices.source].classicSaveProfile = selection == .migrated ? adoption.profile : adoption.seed.gbaProfile
            }
        }
    }

    private func requireWritableCore() throws {
        guard (try? paths.writableSlot2Core()) != nil else {
            throw StudioError("这个构建缺少支持 GBA 存档写回的 melonDS 内核。")
        }
    }

    private func hostIndex(in games: [Game], matching host: Game) throws -> Int {
        guard host.platform == .ds, let index = games.firstIndex(where: {
            $0.id == host.id && $0.url == host.url && $0.platform == .ds &&
            $0.slot2 == host.slot2 && $0.dsSaveProfile == host.dsSaveProfile
        }) else { throw StaleSelection.game }
        return index
    }

    private func pairIndices(in games: [Game], host: Game, source: Game) throws -> (host: Int, source: Int) {
        let host = try hostIndex(in: games, matching: host)
        guard source.platform == .gba, let source = games.firstIndex(where: {
            $0.id == source.id && $0.url == source.url && $0.platform == .gba &&
            $0.classicSaveProfile == source.classicSaveProfile
        }) else { throw StaleSelection.game }
        return (host, source)
    }
}
