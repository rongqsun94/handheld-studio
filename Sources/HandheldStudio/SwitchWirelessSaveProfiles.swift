import Foundation
import ModernPlatforms

struct SwitchWirelessSaveProfile: Hashable, Sendable {
    struct Position: Codable, Hashable, Sendable {
        let firstGame: UUID
        let secondGame: UUID
        let player: Int
    }

    let console: LocalWirelessSession.Console
    let root: URL
    let position: Position
    let partnerTitle: String

    var label: String { "联机玩家 \(position.player) · \(partnerTitle)" }

    var profile: SwitchSystemProfile? {
        SwitchSystemProfile(engine: console.engine,
                            wirelessPlayer: root.appending(path: "Player \(position.player)", directoryHint: .isDirectory))
    }

    static func candidates(for game: Game, games: [Game], paths: StudioPaths) -> [Self] {
        let canonicalPaths = StudioPaths(data: paths.data.resolvingSymlinksInPath().standardizedFileURL)
        let partners = [game] + games.filter { $0.id != game.id && $0.platform == .switchConsole }
        return [LocalWirelessSession.Console.switchConsole, .switchRyubing].flatMap { console in
            partners.flatMap { partner in
                [Self(console: console, root: canonicalPaths.wirelessLinkDirectory(game, with: partner, console: console),
                      position: Position(firstGame: game.id, secondGame: partner.id, player: 1), partnerTitle: partner.title),
                 Self(console: console, root: canonicalPaths.wirelessLinkDirectory(partner, with: game, console: console),
                      position: Position(firstGame: partner.id, secondGame: game.id, player: 2), partnerTitle: partner.title)]
            }
        }
    }
}
