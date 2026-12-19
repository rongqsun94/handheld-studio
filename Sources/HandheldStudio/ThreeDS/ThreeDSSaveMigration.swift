import Foundation
import ModernPlatforms

enum ThreeDSSaveLocation: Hashable, Sendable {
    case builtIn, standalone, compatibility, manual
    case recovered(URL)
    case wireless(ThreeDSWirelessSaveProfile)
    case backup(URL)

    fileprivate var wirelessRoot: URL? {
        if case .wireless(let profile) = self { return profile.root }
        return nil
    }

    fileprivate func sdCard(builtIn: URL, compatibility: URL, standalone: URL?, manual: URL?) throws -> URL {
        switch self {
        case .builtIn: return builtIn
        case .recovered(let card), .backup(let card): return card
        case .wireless(let profile): return try profile.sdCard()
        case .standalone:
            guard let standalone else { throw ModernLaunchError.emulatorNotFound(.azahar) }
            return try AzaharSDCard.standalone(application: standalone)
        case .compatibility: return try AzaharSDCard.compatibility(profile: compatibility, allowCustomStorage: false)
        case .manual:
            guard let manual else { throw StudioError("请选择 Azahar 的 SDMC 目录。") }
            return try AzaharSDCard.validateSelection(manual)
        }
    }
}

struct ThreeDSSaveChoices: Sendable {
    let archive: ThreeDSSave
    let standaloneApplication: URL?
    let recoveredCards: [URL]
    let wirelessProfiles: [ThreeDSWirelessSaveProfile]
    let backups: [URL]
    fileprivate let gameID: Game.ID
    fileprivate let applicationOverride: URL?
}

extension StudioCoordinator {
    func discoverThreeDSSaves(for requested: Game) async throws -> ThreeDSSaveChoices {
        let game = try currentThreeDSSaveGame(matching: requested)
        let games = library.games
        let paths = library.paths
        let application = engineOverride(.azahar)
        let backups = threeDSSaveBackups(for: game)
        let choices = try await Task.detached(priority: .userInitiated) {
            guard let save = ThreeDSSave(game: game) else { throw Self.changedThreeDSSaveGame }
            return ThreeDSSaveChoices(
                archive: save,
                standaloneApplication: ModernLauncher.installedApplication(for: .azahar, override: application),
                recoveredCards: save.otherBuiltInCards(for: game, paths: paths),
                wirelessProfiles: ThreeDSWirelessSaveProfile.candidates(for: game, games: games, paths: paths),
                backups: save.backupCards(in: backups),
                gameID: game.id,
                applicationOverride: application
            )
        }.value
        try Task.checkCancellation()
        _ = try currentThreeDSSaveGame(matching: requested)
        return choices
    }

    func copyThreeDSSave(for requested: Game, choices: ThreeDSSaveChoices,
                         from source: ThreeDSSaveLocation, to destination: ThreeDSSaveLocation,
                         manualSource: URL?, manualDestination: URL?) async throws -> (backup: URL?, backups: [URL]) {
        try await withGameOperation(.updatingSaves) {
            let game = try currentThreeDSSaveGame(matching: requested)
            guard choices.gameID == game.id else { throw Self.changedThreeDSSaveGame }
            try Task.checkCancellation()
            guard runtime.game?.platform != .threeDS, !runtime.isGameTransitionInProgress else {
                throw StudioError("请退出正在运行的 3DS 游戏和 Azahar，再复制存档。")
            }
            let archive = choices.archive
            let builtIn = library.paths.azaharBuiltInSDCard(for: game)
            let compatibility = library.paths.azaharCompatibilityProfile
            let savesDirectory = library.paths.gameSavesDirectory
            let backups = threeDSSaveBackups(for: game)
            let standalone = choices.standaloneApplication
            let sourceSelection = source == .manual ? manualSource : nil
            let destinationSelection = destination == .manual ? manualDestination : nil
            let wirelessRoots = [source.wirelessRoot, destination.wirelessRoot].compactMap { $0 }
            return try await ModernLauncher.withAzaharClosed(using: standalone ?? choices.applicationOverride) {
                guard ThreeDSSave(game: game)?.titleID == archive.titleID else { throw Self.changedThreeDSSaveGame }
                let scoped = [sourceSelection, destinationSelection].compactMap { $0 }
                    .filter { $0.startAccessingSecurityScopedResource() }
                defer { for url in scoped.reversed() { url.stopAccessingSecurityScopedResource() } }
                let backup = try LocalWirelessSession.withIdleThreeDSProfiles(wirelessRoots) {
                    let sourceCard = try source.sdCard(builtIn: builtIn, compatibility: compatibility,
                                                       standalone: standalone, manual: sourceSelection)
                    let destinationCard = try destination.sdCard(builtIn: builtIn, compatibility: compatibility,
                                                                 standalone: standalone, manual: destinationSelection)
                    return try archive.copy(from: sourceCard, to: destinationCard, backups: backups,
                                            savesDirectory: savesDirectory)
                }
                return (backup, archive.backupCards(in: backups))
            }
        }
    }

    private func currentThreeDSSaveGame(matching requested: Game) throws -> Game {
        guard let game = library.games.first(where: { $0.id == requested.id && $0.platform == .threeDS }),
              game.url == requested.url, game.threeDSInstalledApplication == requested.threeDSInstalledApplication else {
            throw Self.changedThreeDSSaveGame
        }
        return game
    }

    private func threeDSSaveBackups(for game: Game) -> URL {
        library.paths.gameDirectory(game).appending(path: "3DS Save Backups", directoryHint: .isDirectory)
    }

    private nonisolated static var changedThreeDSSaveGame: StudioError {
        StudioError("3DS 游戏卡带或安装资料已变更，请重新打开存档迁移。")
    }
}
