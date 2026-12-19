import ModernPlatforms
import ROMCatalog

enum StudioSheet: Identifiable {
    enum GameAction: Hashable {
        case cartridgePatch, cartridgePatchInfo
        case slot2, slot2Save, cableLink, eReaderLink
        case dsWireless, dsi, dsInfrared, dsDownloadPlay, pocketWalker
        case switchMods, switchInspection, switchSave, switchUpdate, switchDLC
        case threeDSInspection, threeDSSave, threeDSUpdate, threeDSTexture
        case localWireless(LocalWirelessSession.Console)
    }

    enum ID: Hashable {
        case game(Game.ID, GameAction)
        case dsSystem
        case switchSystem
        case localRoom(LocalWirelessSession.Console)
    }

    case game(Game, action: GameAction)
    case dsSystem(issue: DSBootIssue? = nil)
    case switchSystem(initialEngine: ModernEngine)
    case localRoom(LocalWirelessSession.Console)

    var id: ID {
        switch self {
        case .game(let game, let action): .game(game.id, action)
        case .dsSystem: .dsSystem
        case .switchSystem: .switchSystem
        case .localRoom(let console): .localRoom(console)
        }
    }
}
