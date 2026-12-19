import Combine
import Foundation
import ModernPlatforms
import ROMCatalog

@MainActor
final class StudioCoordinator: ObservableObject {
    enum Activity: Equatable {
        case installing, opening, closing, updatingSaves, applyingPatch, session
    }

    enum Issue: Error, Equatable {
        case busy
        case invalidExternalApplication(ModernEngine)
    }

    enum ImportIntent {
        case library
        case openDocument
        case commandLine(motion: EdenMotionSettings.Controller?)
    }

    enum Launch {
        case builtIn(Game, printer: Bool, installing: Bool)
        case external(ExternalLaunch)
    }

    struct ExternalLaunch {
        let game: Game
        let engine: ModernEngine
        var useCompatibility = false
        var azaharResolution: AzaharVulkanResolution?
        var motionMode: SwitchMotionMode?
        var applicationOverride: URL?
    }

    let library: Library
    let runtime: Runtime
    let switchMotion: SwitchMotionSession
    private let preferences: UserDefaults
    private let resolveEngineOverride: (@MainActor (ModernEngine) -> URL?)?
    private var presentationObservation: AnyCancellable?
    @Published private var pendingActivity: Activity?
    @Published private(set) var activeImports = 0
    @Published private(set) var importingSamples = false

    init(library: Library, runtime: Runtime, switchMotion: SwitchMotionSession, preferences: UserDefaults = .standard,
         engineOverride: (@MainActor (ModernEngine) -> URL?)? = nil) {
        self.library = library
        self.runtime = runtime
        self.switchMotion = switchMotion
        self.preferences = preferences
        resolveEngineOverride = engineOverride
        presentationObservation = Publishers.Merge3(library.objectWillChange, runtime.objectWillChange,
                                                     switchMotion.objectWillChange).sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    var gameTransitionInProgress: Bool { pendingActivity != nil || runtime.isGameTransitionInProgress }

    var gameTransitionActivity: Activity? {
        if pendingActivity == .installing { return .installing }
        if runtime.isRetiringGame { return .closing }
        if let pendingActivity { return pendingActivity }
        if runtime.isOpeningGame { return .opening }
        return runtime.isGameTransitionInProgress ? .session : nil
    }

    func withGameOperation<Value>(_ activity: Activity, operation: () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard !gameTransitionInProgress else { throw Issue.busy }
        pendingActivity = activity
        defer { pendingActivity = nil }
        return try await operation()
    }

    func engineOverride(_ engine: ModernEngine) -> URL? {
        if let resolveEngineOverride { return resolveEngineOverride(engine) }
        guard let path = preferences.string(forKey: Self.enginePreferenceKey(engine)), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }

    func selectEngineApplication(_ url: URL, for engine: ModernEngine) throws {
        guard ModernLauncher.installedApplication(for: engine, override: url) != nil else {
            throw Issue.invalidExternalApplication(engine)
        }
        objectWillChange.send()
        preferences.set(url.path, forKey: Self.enginePreferenceKey(engine))
    }

    private static func enginePreferenceKey(_ engine: ModernEngine) -> String {
        switch engine {
        case .melonDS: "melonDSPath"
        case .azahar: "azaharPath"
        case .eden: "edenPath"
        case .ryubing: "ryubingPath"
        }
    }

    func importGames(_ urls: [URL], intent: ImportIntent) async throws -> Launch? {
        activeImports += 1
        defer { activeImports -= 1 }
        let games = try await library.importFiles(urls)
        return launchAfterImport(games, intent: intent, hasActiveGame: runtime.game != nil)
    }

    func launchAfterImport(_ games: [Game], intent: ImportIntent, hasActiveGame: Bool) -> Launch? {
        if case .library = intent, hasActiveGame { return nil }
        guard let game = games.first, games.allSatisfy({ $0.id == game.id }) else { return nil }
        if case .commandLine(let controller?) = intent, game.platform == .switchConsole {
            return .external(.init(game: game, engine: .eden, motionMode: .controller(controller)))
        }
        return launchPlan(for: game)
    }

    func importBundledSamples(in folder: URL) async throws {
        guard !importingSamples else { return }
        importingSamples = true
        defer { importingSamples = false }
        let files = await Task.detached {
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        }.value
        guard !files.isEmpty else { throw StudioError("当前构建没有附带测试游戏。") }
        try library.insertBundledSamples(files.sorted { $0.lastPathComponent < $1.lastPathComponent })
    }

    func launchPlan(for game: Game, forceExternal: Bool = false, printer: Bool = false) -> Launch {
        if game.platform == .threeDS, !forceExternal, runsInternally(game), ThreeDSFile.requiresInstallation(game.url) {
            return .builtIn(game, printer: false, installing: true)
        }
        if game.platform == .threeDS, !forceExternal, game.threeDSLaunchMode == .compatibility {
            return .external(.init(game: game, engine: .azahar, useCompatibility: true))
        }
        if game.platform == .threeDS, game.threeDSLaunchMode == .standalone {
            return .external(.init(game: game, engine: .azahar))
        }
        if let modern = game.platform.modern, forceExternal || !runsInternally(game) {
            return .external(.init(game: game, engine: modern == .nintendoSwitch ? game.switchEngine : modern.defaultEngine))
        }
        return .builtIn(game, printer: printer, installing: false)
    }

    func launchBuiltIn(_ game: Game, printer: Bool, installing: Bool) async throws {
        try await withGameOperation(installing ? .installing : .opening) {
            let ready = if installing { try await library.prepareThreeDSApplication(game) } else { game }
            pendingActivity = .opening
            try await runtime.openInBackground(ready, printer: printer)
            try library.markPlayed(ready)
        }
    }

    func closeGame() async throws {
        try await withGameOperation(.closing) { try await runtime.closeInBackground() }
    }

    func applyCartridgePatch(_ patch: URL, to game: Game, verifying expected: CartridgePatchChecksum? = nil) async throws -> Game {
        try await withGameOperation(.applyingPatch) { try await library.applyCartridgePatch(patch, to: game, verifying: expected) }
    }

    func runsInternally(_ game: Game) -> Bool {
        guard let core = game.platform.core else { return false }
        if game.platform != .threeDS { return true }
        if runtime.paths.enhancedCore(for: game.platform.romPlatform) != nil { return true }
        return (try? runtime.paths.core(core)) != nil
    }

    func launchExternal(_ request: ExternalLaunch,
                        onSwitchFailure: @escaping @MainActor (ModernLaunchError) -> Void) async throws {
        try await withGameOperation(.opening) {
            let game = request.game
            let engine = request.engine
            let applicationOverride: URL?
            if engine == .eden, request.applicationOverride == nil, game.preferredEdenGraphicsFix == true {
                applicationOverride = try preferredEdenGraphicsApplication()
            } else {
                applicationOverride = request.applicationOverride ?? engineOverride(engine)
            }
            let compatibility = request.useCompatibility ? library.paths.azaharCompatibilityProfile : nil
            let application = try ModernLauncher.preflightLaunch(game.url, on: engine, using: applicationOverride,
                                                                  azaharCompatibilityProfile: compatibility,
                                                                  azaharVulkanResolution: request.azaharResolution)
            if engine == .ryubing,
               let profile = SwitchSystemProfile(engine: engine, application: application, game: game.url,
                                                 ryubingHomebrewProfile: library.paths.ryubingHomebrewProfile) {
                let archive = game.url
                try await Task.detached { try RyubingUpdateStore.checkSelectedUpdate(for: archive, profile: profile) }.value
            }

            try await runtime.closeInBackground()
            func start(_ motion: EdenMotionSettings?) async throws {
                try await ModernLauncher.launch(game.url, on: engine, using: application,
                                                ryubingHomebrewProfile: library.paths.ryubingHomebrewProfile,
                                                azaharCompatibilityProfile: compatibility,
                                                azaharVulkanResolution: request.azaharResolution,
                                                edenGameUpdate: game.switchEdenUpdates?.startup,
                                                edenGameDLC: game.switchEdenDLC?.startup, edenMotion: motion,
                                                switchRenderScale: game.switchRenderScale(for: engine),
                                                switchTitleIDHint: game.switchModTitleIDs?[engine.rawValue] ??
                                                    game.switchUpdateTitleID ?? game.switchDLCTitleID ?? game.switchSaveTitleID,
                                                onSwitchFailure: onSwitchFailure)
            }
            if engine == .eden, let mode = request.motionMode ?? game.edenMotionMode {
                try await switchMotion.start(mode: mode) { try await start($0) }
            } else {
                try await start(nil)
            }
            try library.markPlayed(game)
        }
    }

    func launchLocalWireless(_ first: Game, _ second: Game, session: LocalWirelessSession, followsContent: Bool,
                             reportHistoryError: @MainActor (Error) -> Void) async throws {
        try await withGameOperation(.opening) {
            let console = session.console
            if console == .threeDS, ModernLauncher.azaharUpdateInProgress {
                throw ModernLaunchError.azaharUpdateInProgress
            }

            try await runtime.closeInBackground()
            let firstLaunch: (game: Game, program: URL)
            let secondLaunch: (game: Game, program: URL)
            if console == .threeDS {
                firstLaunch = try await library.prepareThreeDSWirelessProgram(first)
                secondLaunch = first.id == second.id ? firstLaunch : try await library.prepareThreeDSWirelessProgram(second)
            } else {
                firstLaunch = (first, first.url)
                secondLaunch = (second, second.url)
            }
            let updates = followsContent && console == .threeDS ? try ThreeDSWirelessUpdates(
                first: threeDSWirelessUpdateSource(for: firstLaunch.game, player: .first),
                second: threeDSWirelessUpdateSource(for: secondLaunch.game, player: .second)
            ) : nil
            let edenContent = followsContent && console == .switchConsole
                ? EdenWirelessContent(first: first.edenWirelessSelection, second: second.edenWirelessSelection)
                : nil
            let ryubingContent = followsContent && console == .switchRyubing
                ? RyubingWirelessContent(first: first.canFollowRyubingWirelessContent,
                                         second: second.canFollowRyubingWirelessContent)
                : nil
            let pair = library.paths.wirelessLinkDirectory(first, with: second, console: console)
            try Task.checkCancellation()
            try await session.start(firstLaunch.program, secondLaunch.program, profileRoot: pair,
                                    using: engineOverride(console.engine),
                                    threeDSUpdates: updates, edenContent: edenContent,
                                    ryubingHomebrewProfile: library.paths.ryubingHomebrewProfile, ryubingContent: ryubingContent)
            do { try library.markPlayed(first) }
            catch { reportHistoryError(error) }
        }
    }

    func launchDSi(_ game: Game, bootingGame: Bool) async throws {
        try await withGameOperation(.opening) {
            _ = try DSiCompanion.application().get()
            try await closeForDSOperation()
            let profile = try library.withDSiProfile(for: game) { $0 }
            try await Task.detached(priority: .userInitiated) {
                try profile.prepare(bootingGame: bootingGame)
            }.value
            try Task.checkCancellation()
            try await DSiCompanion.launch(profile, bootingGame: bootingGame)
            if bootingGame { try library.markPlayed(game) }
        }
    }

    func adoptDSiSave(for game: Game) async throws -> URL? {
        try await withGameOperation(.updatingSaves) {
            try await closeForDSOperation()
            return try library.withDSiProfile(for: game) { try $0.adopt() }
        }
    }

    func launchCableLink(_ requestedFirst: Game, request: CableLinkRequest,
                         reportHistoryError: @MainActor (Error) -> Void) async throws {
        try await withGameOperation(.opening) {
            guard let first = matchingLibraryGame(requestedFirst), let second = matchingLibraryGame(request.opponent) else {
                throw StudioError("联机游戏已变更，请重新打开联机设置。")
            }
            let link = CableLinkRequest(opponent: second, firstSave: request.firstSave, secondSave: request.secondSave,
                                        infraredOnly: request.infraredOnly, wirelessAdapter: request.wirelessAdapter,
                                        eReader: request.eReader)
            try await runtime.openInBackground(first, link: link)
            do { try library.markPlayed(first) }
            catch { reportHistoryError(error) }
        }
    }

    func launchEReader(_ game: Game, reader: Game, reportHistoryError: @MainActor (Error) -> Void) async throws {
        let link = CableLinkRequest(opponent: reader, firstSave: nil, secondSave: nil, eReader: true)
        try await launchCableLink(game, request: link, reportHistoryError: reportHistoryError)
    }

    func adoptCableSaves(first: Game, second: Game, sides: [CableSaveSide]) async throws {
        try await withGameOperation(.updatingSaves) {
            try requireIdleCableSaveAdoption()
            let paths = library.paths
            let sizes = await Task.detached(priority: .userInitiated) {
                Result {
                    var expected: [CableSaveSide: Int] = [:]
                    for side in sides {
                        let game = side == .player1 ? first : second
                        expected[side] = try ClassicBatteryProbe.size(for: game, paths: paths)
                    }
                    return expected
                }
            }.value
            try Task.checkCancellation()
            try requireIdleCableSaveAdoption()
            try library.adoptCableSaves(first: first, second: second, sides: sides, expectedSizes: sizes.get())
        }
    }

    func pocketWalkerImages(for game: Game) -> PocketWalkerImages {
        PocketWalkerImages(directory: library.paths.gameDirectory(game).appending(path: "Pokéwalker", directoryHint: .isDirectory))
    }

    func launchPocketWalker(_ requested: Game, backups: (firmware: URL, eeprom: URL)?, session: PocketWalkerSession,
                            reportHistoryError: @MainActor (Error) -> Void) async throws {
        try await withGameOperation(.opening) {
            guard !session.running else { throw StudioError("请先结束当前的 Pokéwalker 会话。") }
            guard let game = matchingLibraryGame(requested) else {
                throw StudioError("游戏卡带已变更，请重新打开 Pokéwalker 设置。")
            }
            let images = pocketWalkerImages(for: game)
            let paths = library.paths
            try await Task.detached(priority: .userInitiated) {
                guard PocketWalkerSession.supports(game) else { throw StudioError("请选择支持 Pokéwalker 的 DS 游戏。") }
                guard PocketWalkerSession.helper != nil else {
                    throw StudioError("需要 Pokéwalker 模拟核心及完整的固件和 EEPROM 备份。")
                }
                _ = try DSAccessoryCores(paths: paths).require(.pocketWalker)
                if !images.installed, let backups {
                    try images.install(firmware: backups.firmware, eeprom: backups.eeprom)
                }
                guard images.installed else { throw StudioError("需要 Pokéwalker 模拟核心及完整的固件和 EEPROM 备份。") }
            }.value
            try await closeForDSOperation()
            let connection = try await session.start(images: images)
            var cartridge = game
            cartridge.slot2 = nil
            do { try await runtime.openInBackground(cartridge, pocketWalker: connection) }
            catch { session.close(); throw error }
            do { try library.markPlayed(game) }
            catch { reportHistoryError(error) }
        }
    }

    private func matchingLibraryGame(_ requested: Game) -> Game? {
        library.games.first { $0.id == requested.id && $0.platform == requested.platform && $0.url == requested.url }
    }

    private func requireIdleCableSaveAdoption() throws {
        guard runtime.game == nil, !runtime.isGameTransitionInProgress else {
            throw StudioError("请先结束游戏，再采用联机存档。")
        }
    }

    func launchDSLink(_ requestedFirst: Game, with requestedSecond: Game, session: DSInfraredSession,
                      downloadPlay: Bool = false, startFresh: Bool = false,
                      linkStart: DSLinkSaveProfiles.Start = .resume,
                      reportHistoryError: @MainActor (Error) -> Void) async throws {
        try await withGameOperation(.opening) {
            guard !session.active else { throw StudioError("请先结束当前 DS 联机。") }
            try await closeForDSOperation()
            guard let first = library.games.first(where: { $0.id == requestedFirst.id && $0.platform == .ds }),
                  let second = library.games.first(where: { $0.id == requestedSecond.id && $0.platform == .ds }) else {
                throw StudioError("请在 Handheld Studio 中选择两份可读取的 DS 游戏。")
            }
            try await session.start(first, second, paths: library.paths, downloadPlay: downloadPlay,
                                    startFresh: startFresh, linkStart: linkStart) {
                try library.validateDSLinkSoloSelection(first: first, second: second)
            }
            do { try library.markPlayed(first) }
            catch { reportHistoryError(error) }
        }
    }

    func adoptDSLinkSaves(first: Game, second: Game, sides: [CableSaveSide], session: DSInfraredSession) async throws {
        try await withGameOperation(.updatingSaves) {
            try await closeForDSSaveChange(in: session, downloadPlay: false)
            try library.adoptDSLinkSaves(first: first, second: second, sides: sides)
        }
    }

    func selectDSLinkSaves(_ selection: CableSaveSelection, first: Game, second: Game, adoption: DSLinkSaveAdoption,
                           session: DSInfraredSession) async throws {
        try await withGameOperation(.updatingSaves) {
            try await closeForDSSaveChange(in: session, downloadPlay: false)
            try library.selectDSLinkSaves(selection, first: first, second: second, adoption: adoption)
        }
    }

    func adoptDSDownloadPlaySaves(host: Game, source: Game, session: DSInfraredSession) async throws {
        try await withGameOperation(.updatingSaves) {
            try await closeForDSSaveChange(in: session, downloadPlay: true)
            try await library.updateDownloadPlayInBackground(.adopt(host: host, source: source))
        }
    }

    func selectDSDownloadPlaySaves(_ selection: DSDownloadPlaySelection, host: Game, source: Game,
                                   adoption: DSDownloadPlayAdoption, session: DSInfraredSession) async throws {
        try await withGameOperation(.updatingSaves) {
            try await closeForDSSaveChange(in: session, downloadPlay: true)
            try await library.updateDownloadPlayInBackground(.select(selection, host: host, source: source, adoption: adoption))
        }
    }

    func selectDSMigrationChain(_ selection: DSDownloadPlaySelection, host: Game, source: Game,
                                 adoption: DSDownloadPlayAdoption, session: DSInfraredSession) async throws {
        try await withGameOperation(.updatingSaves) {
            try await closeForDSSaveChange(in: session, downloadPlay: true)
            try await library.updateDownloadPlayInBackground(.selectChain(selection, host: host, source: source, adoption: adoption))
        }
    }

    func updateSlot2(_ action: Slot2Library.Action) async throws {
        try await withGameOperation(.updatingSaves) {
            try await library.updateSlot2InBackground(action)
        }
    }

    func exportSlot2Save(for host: Game, cartridge: Slot2Cartridge, to output: URL) async throws {
        try await withGameOperation(.updatingSaves) {
            try Task.checkCancellation()
            let task = Task.detached(priority: .userInitiated) { [paths = library.paths] in
                let copy = try Slot2PairedSaves.exportCartridgeSave(paths: paths, host: host, cartridge: cartridge)
                try Task.checkCancellation()
                let scoped = output.startAccessingSecurityScopedResource()
                defer { if scoped { output.stopAccessingSecurityScopedResource() } }
                try copy.write(to: output, options: .atomic)
            }
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        }
    }

    private func closeForDSSaveChange(in session: DSInfraredSession, downloadPlay: Bool) async throws {
        let message = downloadPlay ? "请先退出两扇下载游玩窗口。" : "请先退出两扇 DS 联机窗口。"
        guard !session.active else { throw StudioError(message) }
        try await closeForDSOperation()
        guard !session.active else { throw StudioError(message) }
    }

    private func closeForDSOperation() async throws {
        try await runtime.closeInBackground()
        try Task.checkCancellation()
    }

    private func preferredEdenGraphicsApplication() throws -> URL {
        guard let repaired = ModernLauncher.edenGraphicsApplication() else {
            throw StudioError("当前 Mac 无法使用 Eden 图形修复版。请在这款游戏的「Eden 应用」菜单中关闭图形修复版选项。")
        }
        if let standard = ModernLauncher.installedApplication(for: .eden, override: engineOverride(.eden)),
           let standardProfile = SwitchSystemProfile(engine: .eden, application: standard),
           let repairedProfile = SwitchSystemProfile(engine: .eden, application: repaired) {
            func paths(_ profile: SwitchSystemProfile) -> [String] {
                [profile.directory, profile.keys, profile.firmware, profile.modRoot, profile.saveRoot,
                 profile.accountProfiles, profile.edenConfiguration].compactMap { $0?.resolvingSymlinksInPath().path }
            }
            guard paths(standardProfile) == paths(repairedProfile) else {
                throw StudioError("图形修复版与当前 Eden 使用不同的系统资料或存档目录。请在这款游戏的「Eden 应用」菜单中关闭图形修复版选项。")
            }
        }
        return repaired
    }

    private func threeDSWirelessUpdateSource(for game: Game, player: ThreeDSWirelessUpdates.Player) throws -> ThreeDSUpdateStore? {
        guard let titleID = game.threeDSBaseTitleID else { return nil }
        let card: URL
        do {
            switch game.threeDSLaunchMode {
            case .automatic where ThreeDSFile.requiresInstallation(game.url) || runsInternally(game):
                card = library.paths.azaharBuiltInSDCard(for: game)
            case .compatibility:
                card = try AzaharSDCard.compatibility(profile: library.paths.azaharCompatibilityProfile)
            case .automatic, .standalone:
                guard let application = ModernLauncher.installedApplication(for: .azahar, override: engineOverride(.azahar)) else {
                    throw ModernLaunchError.emulatorNotFound(.azahar)
                }
                card = try AzaharSDCard.standalone(application: application)
            }
        } catch {
            throw ThreeDSWirelessUpdates.Failure(player: player, step: .singlePlayerStorage, cause: error)
        }
        return ThreeDSUpdateStore(sdCard: card, baseTitleID: titleID)
    }
}
