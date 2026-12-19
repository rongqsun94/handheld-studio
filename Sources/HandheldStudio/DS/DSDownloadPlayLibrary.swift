import Foundation

struct DSDownloadPlayLibrary {
    typealias Edit = (inout [Game]) throws -> Void

    enum Action: Sendable {
        case adopt(host: Game, source: Game)
        case select(DSDownloadPlaySelection, host: Game, source: Game, adoption: DSDownloadPlayAdoption?)
        case selectChain(DSDownloadPlaySelection, host: Game, source: Game, adoption: DSDownloadPlayAdoption)
    }

    let paths: StudioPaths
    let games: [Game]

    func perform(_ action: Action, publish: (Edit) throws -> Void) throws {
        switch action {
        case .adopt(let host, let source):
            try adopt(host: host, source: source, publish: publish)
        case .select(let selection, let host, let source, let adoption):
            try select(selection, host: host, source: source, adoption: adoption, publish: publish)
        case .selectChain(let selection, let host, let source, let adoption):
            try selectMigrationChain(selection, host: host, source: source, adoption: adoption, publish: publish)
        }
    }

    // The caller publishes while workspace and solo-save locks are still held.
    private func adopt(host: Game, source: Game, publish: (Edit) throws -> Void) throws {
        guard let pair = currentPair(host: host, source: source) else {
            throw StudioError("请先把迁移两端的 DS 游戏加入游戏库。")
        }
        let saves = DSDownloadPlaySaves(paths: paths, host: pair.host, source: pair.source)
        try saves.withAdoptableProfiles { adoption in
            try publish { updated in
                let indices = try validatedIndices(in: updated, host: pair.host, source: pair.source)
                updated[indices.host].dsSaveProfile = adoption.profile
                updated[indices.source].dsSaveProfile = adoption.profile
                var history = updated[indices.host].dsDownloadPlayAdoptions ?? []
                history.append(adoption)
                updated[indices.host].dsDownloadPlayAdoptions = history
            }
        }
    }

    func selection(host: Game, source: Game) -> DSDownloadPlaySelection? {
        guard let pair = currentPair(host: host, source: source),
              let adoption = latestAdoption(host: pair.host, source: pair.source) else { return nil }
        return adoption.selection(host: pair.host, source: pair.source)
    }

    private func select(_ selection: DSDownloadPlaySelection, host: Game, source: Game,
                        adoption requested: DSDownloadPlayAdoption?, publish: (Edit) throws -> Void) throws {
        guard let pair = currentPair(host: host, source: source),
              let adoption = requested ?? latestAdoption(host: pair.host, source: pair.source),
              pair.host.dsDownloadPlayAdoptions?.contains(adoption) == true,
              let current = adoption.selection(host: pair.host, source: pair.source) else {
            throw StudioError("这两款游戏没有可一起恢复的迁移记录。")
        }
        guard current != selection else { return }
        let saves = DSDownloadPlaySaves(paths: paths, host: pair.host, source: pair.source)
        try saves.withSelectableProfiles(selection, adoption: adoption) {
            try publish { updated in
                let indices = try validatedIndices(in: updated, host: pair.host, source: pair.source)
                guard updated[indices.host].dsDownloadPlayAdoptions?.contains(adoption) == true else {
                    throw StudioError("这组游戏的迁移记录已更新。")
                }
                let profiles = adoption.profiles(for: selection)
                updated[indices.host].dsSaveProfile = profiles.host
                updated[indices.source].dsSaveProfile = profiles.source
            }
        }
    }

    func migrationChain(host: Game, source: Game, adoption: DSDownloadPlayAdoption) -> DSMigrationChain? {
        guard let pair = currentPair(host: host, source: source),
              let earlier = pair.source.slot2SaveAdoptions?.last(where: { $0.profile == adoption.previousSourceProfile }),
              let gba = games.first(where: { $0.id == earlier.seed.sourceID }) else { return nil }
        return DSMigrationChain(host: pair.host, source: pair.source, gba: gba, download: adoption, slot2: earlier)
    }

    private func selectMigrationChain(_ selection: DSDownloadPlaySelection, host: Game, source: Game,
                                      adoption: DSDownloadPlayAdoption, publish: (Edit) throws -> Void) throws {
        guard let chain = migrationChain(host: host, source: source, adoption: adoption), let current = chain.selection else {
            throw StudioError("三款游戏当前使用的进度与所选迁移记录不同。")
        }
        guard current != selection else { return }
        try chain.withSelection(selection, paths: paths) {
            try publish { updated in
                let indices = try validatedIndices(in: updated, host: chain.host, source: chain.source)
                guard let gbaIndex = updated.firstIndex(where: { $0.id == chain.gba.id && $0.url == chain.gba.url && $0.platform == .gba }),
                      updated[gbaIndex].classicSaveProfile == chain.gba.classicSaveProfile,
                      updated[indices.source].slot2SaveAdoptions?.contains(chain.slot2) == true,
                      updated[indices.host].dsDownloadPlayAdoptions?.contains(chain.download) == true else {
                    throw StudioError("游戏库中的迁移进度已变更，请重新打开迁移记录。")
                }
                let target = chain.profiles(for: selection)
                updated[indices.host].dsSaveProfile = target.host
                updated[indices.source].dsSaveProfile = target.source
                updated[gbaIndex].classicSaveProfile = target.gba
            }
        }
    }

    private func currentPair(host: Game, source: Game) -> (host: Game, source: Game)? {
        guard let currentHost = games.first(where: { $0.id == host.id }),
              let currentSource = games.first(where: { $0.id == source.id }) else { return nil }
        return (currentHost, currentSource)
    }

    private func latestAdoption(host: Game, source: Game) -> DSDownloadPlayAdoption? {
        host.dsDownloadPlayAdoptions?.last(where: { $0.selection(host: host, source: source) != nil })
    }

    private func validatedIndices(in items: [Game], host: Game, source: Game) throws -> (host: Int, source: Int) {
        guard let hostIndex = items.firstIndex(where: { $0.id == host.id }),
              let sourceIndex = items.firstIndex(where: { $0.id == source.id }),
              items[hostIndex].url == host.url, items[sourceIndex].url == source.url,
              items[hostIndex].dsSaveProfile == host.dsSaveProfile,
              items[sourceIndex].dsSaveProfile == source.dsSaveProfile else {
            throw StudioError("游戏库中的单人存档已变更。两份迁移存档仍保留。")
        }
        return (hostIndex, sourceIndex)
    }
}
