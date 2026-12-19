import AppKit
import Foundation
import ModernPlatforms
import ROMCatalog

struct StudioError: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

@MainActor
final class Library: ObservableObject {
    @Published private(set) var games: [Game]
    @Published var selected: Game.ID?
    @Published var platform: Platform?
    @Published var search = ""
    let paths: StudioPaths
    private let catalog: PokemonCatalog?
    private let persistence: LibraryPersistence
    private var publishedRevision: UInt64 = 0

    convenience init(paths: StudioPaths, bundledSamples: URL? = Library.bundledSampleDirectory) {
        self.init(persistence: LibraryPersistence(paths: paths, bundledSamples: bundledSamples))
    }

    init(persistence: LibraryPersistence) {
        paths = persistence.paths
        self.persistence = persistence
        catalog = PokemonCatalog.defaultURL().flatMap { try? PokemonCatalog.load(at: $0) }
        games = (try? persistence.readGames()) ?? []
        selected = games.sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }.first?.id
    }

    nonisolated static var bundledSampleDirectory: URL? {
        Bundle.main.resourceURL?.appending(path: "Test Games", directoryHint: .isDirectory)
    }

    var filtered: [Game] {
        games.filter { game in
            (platform == nil || game.platform == platform) &&
                (search.isEmpty || game.title.localizedStandardContains(search)
                    || game.fileTitle.localizedStandardContains(search))
        }.sorted { lhs, rhs in
            let left = lhs.lastPlayed ?? .distantPast
            let right = rhs.lastPlayed ?? .distantPast
            return left == right ? lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending : left > right
        }
    }

    var selection: Game? { games.first { $0.id == selected } }

    func choose(_ platform: Platform?) {
        self.platform = platform
        if !filtered.contains(where: { $0.id == selected }) {
            selected = filtered.first?.id
        }
    }

    @discardableResult
    func insert(_ urls: [URL]) throws -> Game? {
        try insertGames(urls).last
    }

    func insertBundledSamples(_ urls: [URL]) throws {
        _ = try insertGames(urls, bundled: true)
    }

    @discardableResult
    func importFiles(_ urls: [URL]) async throws -> [Game] {
        let accessed = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() } }
        let directory = paths.importedGamesDirectory
        let preparation = Task.detached(priority: .userInitiated) {
            try ROMArchiveImport.prepare(urls, in: directory)
        }
        let prepared = try await withTaskCancellationHandler {
            try await preparation.value
        } onCancel: {
            preparation.cancel()
        }
        try Task.checkCancellation()
        return try insertGames(prepared)
    }

    func prepareThreeDSApplication(_ game: Game) async throws -> Game {
        guard game.platform == .threeDS, ThreeDSFile.requiresInstallation(game.url) else { return game }
        let gameDirectory = paths.gameDirectory(game)
        let sdCard = paths.azaharBuiltInSDCard(for: game)
        let task = Task.detached(priority: .userInitiated) {
            try ThreeDSInstalledApplication.prepare(game, gameDirectory: gameDirectory, sdCard: sdCard)
        }
        let installed = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        if let latest = games.first(where: { $0.id == game.id && $0.url == game.url }),
           latest.threeDSInstalledApplication == installed { return latest }
        var prepared = game
        try editLibrary { updated in
            guard let index = updated.firstIndex(where: { $0.id == game.id && $0.url == game.url }),
                  updated[index].threeDSInstalledApplication.map({ $0 == installed }) != false else {
                throw StudioError("游戏条目已变更，请从游戏库重新打开。")
            }
            updated[index].threeDSInstalledApplication = installed
            prepared = updated[index]
        }
        return prepared
    }

    func prepareThreeDSWirelessProgram(_ game: Game) async throws -> (game: Game, program: URL) {
        guard ThreeDSFile.requiresInstallation(game.url) else { return (game, game.url) }
        let prepared = try await prepareThreeDSApplication(game)
        guard let installed = prepared.threeDSInstalledApplication else {
            throw StudioError("找不到已安装的 3DS 游戏程序。")
        }
        let card = paths.azaharBuiltInSDCard(for: prepared)
        let verification = Task.detached(priority: .userInitiated) {
            let file = try installed.program(in: card)
            let hash = try ThreeDSFile.contentDigest(at: file)
            guard hash.map({ String(format: "%02x", $0) }).joined() == installed.programHash else {
                throw MacLaunchError.installedThreeDSProgramMismatch
            }
            return file
        }
        let program = try await withTaskCancellationHandler { try await verification.value } onCancel: { verification.cancel() }
        try Task.checkCancellation()
        return (prepared, program)
    }

    @discardableResult
    func applyCartridgePatch(_ patch: URL, to game: Game, verifying expected: CartridgePatchChecksum? = nil) async throws -> Game {
        guard game.platform.supportsCartridgePatches, games.contains(where: { $0.id == game.id }) else {
            throw StudioError("请先在游戏库中选择支持补丁的卡带游戏。")
        }
        let accessed = [game.url, patch].filter { $0.startAccessingSecurityScopedResource() }
        defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() } }
        let folder = paths.patchedGamesDirectory
        let operation = Task.detached(priority: .userInitiated) {
            try CartridgePatchImport.prepare(source: game, patch: patch, in: folder, verifying: expected)
        }
        let prepared = try await withTaskCancellationHandler {
            try await operation.value
        } onCancel: {
            operation.cancel()
        }
        try Task.checkCancellation()
        let output = prepared.url.standardizedFileURL.resolvingSymlinksInPath()
        guard let platform = Platform.detect(output) else {
            throw StudioError("无法识别补丁后的游戏文件。")
        }
        let label = String(patch.deletingPathExtension().lastPathComponent
            .components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        var patched = Game(id: UUID(), url: output, platform: platform, lastPlayed: nil)
        try editLibrary { updated in
            guard let source = updated.first(where: { $0.id == game.id && $0.url == game.url }) else {
                throw StudioError("原游戏已从游戏库移除，请重新导入后应用补丁。")
            }
            if let index = updated.firstIndex(where: { $0.url.standardizedFileURL.resolvingSymlinksInPath() == output }) {
                if prepared.receipt.addsVerification(to: updated[index].patchReceipt) {
                    updated[index].patchReceipt = prepared.receipt
                }
                patched = updated[index]
            } else {
                patched.catalogName = source.catalogName
                patched.patchedTitle = "\(source.title)（\(label.isEmpty ? "补丁版" : label)）"
                patched.patchReceipt = prepared.receipt
                patched.preferredDSInterpreter = source.preferredDSInterpreter
                patched.preferredDSResolution = source.preferredDSResolution
                patched.preferredDSClock = source.preferredDSClock
                patched.preferredDSFirmwareLanguage = source.preferredDSFirmwareLanguage
                if let model = source.preferredGameBoyModel, GameBoyModel.available(for: patched).contains(model) {
                    patched.preferredGameBoyModel = model
                }
                updated.append(patched)
            }
        }
        search = ""
        if self.platform != nil { self.platform = patched.platform }
        selected = patched.id
        return patched
    }

    private func insertGames(_ urls: [URL], bundled: Bool = false) throws -> [Game] {
        let candidates: [Game] = urls.compactMap { input in
            let url = input.standardizedFileURL.resolvingSymlinksInPath()
            guard url.isFileURL,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let platform = Platform.detect(url) else { return nil }
            let catalogName = (catalog != nil ? ROMInspection.inspect(url) : nil).flatMap {
                catalog?.match($0)?.title.name
            }
            return Game(id: UUID(), url: url, platform: platform, lastPlayed: nil,
                        bundledSample: bundled ? true : nil, catalogName: catalogName)
        }
        guard !candidates.isEmpty else { throw StudioError("请选择支持的游戏文件。") }
        var added: [Game] = []
        try editLibrary { updated in
            for game in candidates {
                if let index = updated.firstIndex(where: {
                    $0.url.standardizedFileURL.resolvingSymlinksInPath() == game.url
                }) {
                    updated[index].catalogName = game.catalogName
                    if bundled { updated[index].bundledSample = true }
                    added.append(updated[index])
                } else {
                    updated.append(game)
                    added.append(game)
                }
            }
        }
        search = ""
        if platform != nil { platform = added.last?.platform }
        selected = added.last?.id
        return added
    }

    func markPlayed(_ game: Game) throws {
        try editLibrary { updated in
            guard let index = updated.firstIndex(where: { $0.id == game.id }) else { return }
            updated[index].lastPlayed = .now
        }
    }

    func setSwitchEngine(_ engine: ModernEngine, for game: Game) throws {
        var updated = games
        guard game.platform == .switchConsole, engine.platform == .nintendoSwitch,
              let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].switchEngine != engine else { return }
        updated[index].preferredSwitchEngine = engine == .eden ? nil : engine.rawValue
        try persist(updated)
    }

    func setSwitchRenderScale(_ scale: SwitchRenderScale?, for game: Game, on engine: ModernEngine) throws {
        var updated = games
        guard game.platform == .switchConsole, engine.platform == .nintendoSwitch,
              let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].switchRenderScale(for: engine) != scale else { return }
        var preferences = updated[index].preferredSwitchRenderScales ?? [:]
        preferences[engine.rawValue] = scale?.rawValue
        updated[index].preferredSwitchRenderScales = preferences.isEmpty ? nil : preferences
        try persist(updated)
    }

    func setEdenMotionMode(_ mode: SwitchMotionMode?, for game: Game) throws {
        var updated = games
        guard game.platform == .switchConsole,
              let index = updated.firstIndex(where: { $0.id == game.id }) else { return }
        let type = mode?.controller?.rawValue
        let supportPlay: Bool? = mode == .supportPlay ? true : nil
        guard updated[index].preferredEdenMotionControllerType != type || updated[index].preferredEdenSupportPlay != supportPlay else { return }
        updated[index].preferredEdenMotionControllerType = type
        updated[index].preferredEdenSupportPlay = supportPlay
        try persist(updated)
    }

    func setEdenGraphicsFix(_ enabled: Bool, for game: Game) throws {
        guard game.platform == .switchConsole else { return }
        try editLibrary { updated in
            guard let index = updated.firstIndex(where: { $0.id == game.id }) else { return }
            updated[index].preferredEdenGraphicsFix = enabled ? true : nil
        }
    }

    func setThreeDSLaunchMode(_ mode: ThreeDSLaunchMode, for game: Game) throws {
        var updated = games
        guard game.platform == .threeDS, !ThreeDSFile.requiresInstallation(game.url),
              let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].threeDSLaunchMode != mode else { return }
        updated[index].preferredThreeDSLaunchMode = mode == .automatic ? nil : mode.rawValue
        try persist(updated)
    }

    func setThreeDSResolution(_ resolution: AzaharVulkanResolution, for game: Game) throws {
        var updated = games
        guard game.platform == .threeDS, resolution.rawValue <= 3,
              let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].preferredThreeDSResolution != resolution.rawValue else { return }
        updated[index].preferredThreeDSResolution = resolution.rawValue
        try persist(updated)
    }

    func setThreeDSTexturePackEnabled(_ enabled: Bool, for game: Game) throws {
        var updated = games
        guard game.platform == .threeDS,
              let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].threeDSTexturePackEnabled != enabled else { return }
        updated[index].preferredThreeDSTexturePackEnabled = enabled ? nil : false
        try persist(updated)
    }

    func switchThreeDSRepresentation(of game: Game, to input: URL) async throws {
        let replacement = input.standardizedFileURL.resolvingSymlinksInPath()
        let usesCompression = ThreeDSFile.compressedExtensions.contains(game.url.pathExtension.lowercased())
        guard game.platform == .threeDS, ThreeDSFile.supportsRepresentationSwitch(game.url),
              ThreeDSFile.supportsRepresentationSwitch(replacement),
              usesCompression != ThreeDSFile.compressedExtensions.contains(replacement.pathExtension.lowercased()) else {
            throw StudioError("请选择同一份游戏的压缩版或原始版。")
        }
        let task = Task.detached(priority: .userInitiated) {
            for candidate in [game.url, replacement] {
                guard let inspection = ThreeDSGameInspection.inspect(candidate), inspection.status == .clearExecutable,
                      (inspection.isCompressed == true) ==
                        ThreeDSFile.compressedExtensions.contains(candidate.pathExtension.lowercased()) else {
                    throw StudioError("请选择文件格式与扩展名一致、可运行的 3DS 游戏。")
                }
            }
            let original = try ThreeDSFile.backupDigests(at: game.url)
            let alternate = try ThreeDSFile.backupDigests(at: replacement)
            guard original.content == alternate.content else {
                throw StudioError("所选备份的游戏内容不同。请选择同一份备份的压缩版或原始版。")
            }
            let compressed = usesCompression ? original.file : alternate.file
            let usesOverrides = [game.url, replacement].contains(where: ThreeDSFile.hasProgramOverrides(at:))
            return (decoded: original.content.description, compressed: compressed.description, usesOverrides: usesOverrides)
        }
        let verified = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        let root = paths.gameDirectory(game)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let access = try SaveProfileAccess(root)
        defer { withExtendedLifetime(access) {} }
        try editLibrary { updated in
            guard let index = updated.firstIndex(where: { $0.id == game.id && $0.url == game.url }) else {
                throw StudioError("游戏条目已变更，请重新打开游戏菜单。")
            }
            guard !updated.contains(where: { $0.url == replacement && $0.id != game.id }) else {
                throw StudioError("这份备份已有独立游戏条目。请选择另一个文件。")
            }
            updated[index].relocate(to: replacement)
            if verified.usesOverrides {
                updated[index].threeDSBackupIdentity = nil
            } else {
                var backups = updated[index].threeDSBackupIdentity ?? ThreeDSBackupIdentity(
                    decodedDigest: verified.decoded, compressedDigests: [])
                if backups.decodedDigest != verified.decoded {
                    backups = ThreeDSBackupIdentity(decodedDigest: verified.decoded, compressedDigests: [])
                }
                backups.compressedDigests.insert(verified.compressed)
                updated[index].threeDSBackupIdentity = backups
            }
        }
        selected = game.id
    }

    func setSwitchModTitleID(_ title: String, engine: ModernEngine, for game: Game) throws {
        var updated = games
        guard game.platform == .switchConsole, engine.platform == .nintendoSwitch,
              let title = SwitchTitleID.normalize(title),
              let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].switchModTitleIDs?[engine.rawValue] != title else { return }
        var titles = updated[index].switchModTitleIDs ?? [:]
        titles[engine.rawValue] = title
        updated[index].switchModTitleIDs = titles
        try persist(updated)
    }

    func setSwitchSaveTitleID(_ title: String, for game: Game) throws {
        var updated = games
        guard game.platform == .switchConsole, let title = SwitchTitleID.normalize(title),
              let index = updated.firstIndex(where: { $0.id == game.id }), updated[index].switchSaveTitleID != title else { return }
        updated[index].switchSaveTitleID = title
        try persist(updated)
    }

    func setSwitchUpdates(title: String, engine: ModernEngine, choices: SwitchUpdateChoices, for game: Game) throws {
        var updated = games
        guard game.platform == .switchConsole, let title = SwitchTitleID.normalize(title),
              let index = updated.firstIndex(where: { $0.id == game.id }) else { return }
        updated[index].switchUpdateTitleID = title
        if engine == .eden { updated[index].switchEdenUpdates = EdenUpdateChoices(titleID: title, choices: choices) }
        if updated != games { try persist(updated) }
    }

    func setSwitchDLC(title: String, eden: EdenDLCChoices?, for game: Game) throws {
        var updated = games
        guard game.platform == .switchConsole, let title = SwitchTitleID.normalize(title),
              let index = updated.firstIndex(where: { $0.id == game.id }) else { return }
        updated[index].switchDLCTitleID = title
        if let eden { updated[index].switchEdenDLC = eden }
        if updated != games { try persist(updated) }
    }

    func setDSInterpreter(_ enabled: Bool, for game: Game) throws {
        var updated = games
        guard game.platform == .ds, let index = updated.firstIndex(where: { $0.id == game.id }),
              (updated[index].preferredDSInterpreter == true) != enabled else { return }
        updated[index].preferredDSInterpreter = enabled ? true : nil
        try persist(updated)
    }

    func setDSResolution(_ resolution: DSResolution, for game: Game) throws {
        var updated = games
        guard game.platform == .ds, let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].dsResolution != resolution else { return }
        updated[index].preferredDSResolution = resolution == .native ? nil : resolution.rawValue
        try persist(updated)
    }

    func setDSClock(_ mode: DSClockMode, for game: Game) throws {
        var updated = games
        guard game.platform == .ds, let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].dsClock != mode else { return }
        updated[index].preferredDSClock = mode == .mac ? nil : mode.rawValue
        try persist(updated)
    }

    func setDSFirmwareLanguage(_ language: DSFirmwareLanguage, for game: Game) throws {
        var updated = games
        guard game.platform == .ds, let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].dsFirmwareLanguage != language else { return }
        updated[index].preferredDSFirmwareLanguage = language.coreOption
        try persist(updated)
    }

    func withDSiProfile<Value>(for requested: Game, perform operation: (DSiGameProfile) throws -> Value) throws -> Value {
        let lock = try SaveProfileAccess(paths.data)
        defer { withExtendedLifetime(lock) {} }
        let latest = try persistence.readGames()
        guard let game = latest.first(where: { $0.id == requested.id }), game.platform == .ds,
              game.url == requested.url, game.dsSaveProfile == requested.dsSaveProfile else {
            throw StudioError("游戏卡带或当前 DS 进度已变更，请重新打开 DSi 模式设置。")
        }
        return try operation(DSiGameProfile(game: game, paths: paths))
    }

    func setGameBoyModel(_ model: GameBoyModel, for game: Game) throws {
        guard game.platform == .gb || game.platform == .gbc else { return }
        try editLibrary { updated in
            guard let index = updated.firstIndex(where: { $0.id == game.id }),
                  updated[index].gameBoyModel != model else { return }
            guard GameBoyModel.available(for: updated[index]).contains(model) else {
                throw MacLaunchError.unsupportedGameBoyModel
            }
            updated[index].preferredGameBoyModel = model == .automatic ? nil : model
        }
    }

    private var dsDownloadPlay: DSDownloadPlayLibrary { DSDownloadPlayLibrary(paths: paths, games: games) }

    func adoptDSDownloadPlaySaves(host: Game, source: Game) throws {
        try updateDownloadPlay(.adopt(host: host, source: source))
    }

    func dsDownloadPlaySelection(host: Game, source: Game) -> DSDownloadPlaySelection? {
        dsDownloadPlay.selection(host: host, source: source)
    }

    func setDSDownloadPlaySelection(_ selection: DSDownloadPlaySelection, host: Game, source: Game,
                                    adoption requested: DSDownloadPlayAdoption? = nil) throws {
        try updateDownloadPlay(.select(selection, host: host, source: source, adoption: requested))
    }

    func dsMigrationChain(host: Game, source: Game, adoption: DSDownloadPlayAdoption) -> DSMigrationChain? {
        dsDownloadPlay.migrationChain(host: host, source: source, adoption: adoption)
    }

    func setDSMigrationChainSelection(_ selection: DSDownloadPlaySelection, host: Game, source: Game,
                                      adoption: DSDownloadPlayAdoption) throws {
        try updateDownloadPlay(.selectChain(selection, host: host, source: source, adoption: adoption))
    }

    private func updateDownloadPlay(_ action: DSDownloadPlayLibrary.Action) throws {
        if let snapshot = try persistence.performDownloadPlay(action, games: games) { acceptArchiveSnapshot(snapshot) }
    }

    func updateDownloadPlayInBackground(_ action: DSDownloadPlayLibrary.Action) async throws {
        try await updateArchiveInBackground { [games] in try $0.performDownloadPlay(action, games: games, cancellable: true) }
    }

    private func updateArchiveInBackground(
        _ update: @escaping @Sendable (LibraryPersistence) throws -> LibraryPersistence.Snapshot?
    ) async throws {
        try Task.checkCancellation()
        let operation = Task.detached(priority: .userInitiated) { [persistence] in try update(persistence) }
        do {
            let snapshot = try await withTaskCancellationHandler { try await operation.value } onCancel: { operation.cancel() }
            // Once the archive was replaced, honor that commit even if the caller subsequently cancelled.
            if let snapshot { acceptArchiveSnapshot(snapshot) }
        } catch let stale as LibraryPersistence.StaleEdit {
            try rejectStaleArchive(stale)
        }
    }

    func adoptDSLinkSaves(first: Game, second: Game, sides: [CableSaveSide]) throws {
        let pair = try dsLinkPair(first: first, second: second)
        let saves = DSLinkSoloSaves(paths: paths, first: pair.first, second: pair.second)
        try saves.withAdoptableProfiles(sides: sides) { adoption in
            try editLibrary { updated in
                let indices = try dsLinkIndices(in: updated, first: pair.first, second: pair.second)
                for participant in adoption.participants {
                    updated[indices[participant.side.rawValue - 1]].dsSaveProfile = adoption.profile
                }
                var history = updated[indices[0]].dsLinkSaveAdoptions ?? []
                history.append(adoption)
                updated[indices[0]].dsLinkSaveAdoptions = history
            }
        }
    }

    func selectDSLinkSaves(_ selection: CableSaveSelection, first: Game, second: Game, adoption: DSLinkSaveAdoption) throws {
        let pair = try dsLinkPair(first: first, second: second)
        guard pair.first.dsLinkSaveAdoptions?.contains(adoption) == true,
              let current = adoption.selection(first: pair.first, second: pair.second) else {
            throw StudioError("找不到与当前 DS 单人存档对应的联机记录。")
        }
        guard current != selection else { return }
        let saves = DSLinkSoloSaves(paths: paths, first: pair.first, second: pair.second)
        try saves.withSelection(selection, adoption: adoption) {
            try editLibrary { updated in
                let indices = try dsLinkIndices(in: updated, first: pair.first, second: pair.second)
                guard updated[indices[0]].dsLinkSaveAdoptions?.contains(adoption) == true else {
                    throw StudioError("这组 DS 联机存档的历史已在另一个窗口更新。")
                }
                for participant in adoption.participants {
                    updated[indices[participant.side.rawValue - 1]].dsSaveProfile =
                        selection == .adopted ? adoption.profile : participant.previousProfile
                }
            }
        }
    }

    private func dsLinkPair(first: Game, second: Game) throws -> (first: Game, second: Game) {
        guard let player1 = games.first(where: { $0.id == first.id && $0.platform == .ds }),
              let player2 = games.first(where: { $0.id == second.id && $0.platform == .ds }) else {
            throw StudioError("请选择游戏库里的两位 DS 联机玩家。")
        }
        return (player1, player2)
    }

    func validateDSLinkSoloSelection(first: Game, second: Game) throws {
        let latest = try persistence.readGames()
        _ = try dsLinkIndices(in: latest, first: first, second: second)
    }

    private func dsLinkIndices(in items: [Game], first: Game, second: Game) throws -> [Int] {
        func managedCartridge(_ game: Game) -> Slot2Cartridge? { game.slot2.flatMap { $0.pair == nil ? nil : $0 } }
        return try [first, second].map { game in
            guard let index = items.firstIndex(where: { $0.id == game.id && $0.platform == .ds }),
                  items[index].url == game.url, items[index].dsSaveProfile == game.dsSaveProfile,
                  managedCartridge(items[index]) == managedCartridge(game) else {
                throw StudioError("游戏库中的 DS 单人存档已变更。联机存档仍然保留。")
            }
            return index
        }
    }

    func adoptCableSaves(first: Game, second: Game, sides: [CableSaveSide], expectedSizes: [CableSaveSide: Int]) throws {
        guard let cable = first.platform.cable, cable == second.platform.cable else {
            throw StudioError("请选择支持同一种联机方式的两款游戏。")
        }
        let work = CableLinkSaves(paths: paths, cable: cable, first: first, second: second)
        try work.withAdoptableProfiles(sides: sides, expectedSizes: expectedSizes) { adoption in
            try editLibrary { updated in
                let indices = try cableSaveIndices(in: updated, first: first, second: second)
                for participant in adoption.participants {
                    updated[indices[participant.side.rawValue - 1]].classicSaveProfile = adoption.profile
                }
                var history = updated[indices[0]].cableSaveAdoptions ?? []
                history.append(adoption)
                updated[indices[0]].cableSaveAdoptions = history
            }
        }
    }

    func selectCableSaves(_ selection: CableSaveSelection, first: Game, second: Game) throws {
        guard let cable = first.platform.cable, cable == second.platform.cable,
              let adoption = first.cableSaveAdoptions?.last(where: { $0.opponentID == second.id }),
              let current = adoption.selection(first: first, second: second) else {
            throw StudioError("这组游戏的存档选择已变更。")
        }
        guard current != selection else { return }
        let work = CableLinkSaves(paths: paths, cable: cable, first: first, second: second)
        try work.withSelectableProfiles(selection, adoption: adoption) {
            try editLibrary { updated in
                let indices = try cableSaveIndices(in: updated, first: first, second: second)
                guard updated[indices[0]].cableSaveAdoptions?.last(where: { $0.opponentID == second.id }) == adoption else {
                    throw StudioError("这组游戏的存档记录已在另一个窗口更新。")
                }
                for participant in adoption.participants {
                    updated[indices[participant.side.rawValue - 1]].classicSaveProfile =
                        selection == .adopted ? adoption.profile : participant.previousProfile
                }
            }
        }
    }

    private func cableSaveIndices(in items: [Game], first: Game, second: Game) throws -> [Int] {
        try [first, second].map { game in
            guard let index = items.firstIndex(where: { $0.id == game.id }),
                  items[index].url == game.url, items[index].platform == game.platform,
                  items[index].classicSaveProfile == game.classicSaveProfile else {
                throw StudioError("游戏库中的单人进度已变更，请重新打开联机设置。")
            }
            return index
        }
    }

    func attachSlot2(rom: URL, save: URL?, to game: Game) throws {
        try updateSlot2(.attach(rom: rom, save: save, host: game))
    }

    func attachManagedSlot2(source: Game, to host: Game) throws {
        try updateSlot2(.attachManaged(source: source, host: host))
    }

    func adoptSlot2Saves(host: Game, source: Game) throws {
        try updateSlot2(.adopt(host: host, source: source))
    }

    func selectSlot2Saves(_ selection: Slot2SaveSelection, adoption: Slot2SaveAdoption, host: Game, source: Game) throws {
        try updateSlot2(.select(selection, adoption: adoption, host: host, source: source))
    }

    func ejectSlot2(from game: Game) throws {
        try updateSlot2(.eject(host: game))
    }

    private func updateSlot2(_ action: Slot2Library.Action) throws {
        do {
            if let snapshot = try persistence.performSlot2(action) { acceptArchiveSnapshot(snapshot) }
        } catch let stale as LibraryPersistence.StaleEdit {
            try rejectStaleArchive(stale)
        }
    }

    func updateSlot2InBackground(_ action: Slot2Library.Action) async throws {
        try await updateArchiveInBackground { try $0.performSlot2(action, cancellable: true) }
    }

    func remove(_ game: Game) throws {
        try persist(games.filter { $0.id != game.id })
        if selected == game.id { selected = filtered.first?.id }
    }

    private func persist(_ updated: [Game]) throws {
        do {
            acceptArchiveSnapshot(try persistence.edit(expecting: games) { $0 = updated })
        } catch let stale as LibraryPersistence.StaleEdit {
            try rejectStaleArchive(stale)
        }
    }

    private func rejectStaleArchive(_ stale: LibraryPersistence.StaleEdit) throws -> Never {
        acceptArchiveSnapshot(stale.latest)
        if !games.contains(where: { $0.id == selected }) { selected = filtered.first?.id }
        throw stale.cause ?? StudioError("游戏库已在另一个窗口更新。已载入最新内容，请重试。")
    }

    private func editLibrary(_ change: (inout [Game]) throws -> Void) throws {
        acceptArchiveSnapshot(try persistence.edit(change))
    }

    func acceptArchiveSnapshot(_ snapshot: LibraryPersistence.Snapshot) {
        guard snapshot.revision > publishedRevision else { return }
        publishedRevision = snapshot.revision
        games = snapshot.games
    }
}
