import Foundation
import ModernPlatforms

struct ThreeDSWirelessSaveProfile: Hashable, Sendable {
    let root: URL
    let player: Int
    let partnerTitle: String
    private let partnerDetail: String?

    var label: String {
        let title = partnerDetail.map { "\(partnerTitle)（\($0)）" } ?? partnerTitle
        return "联机玩家 \(player) · \(title)"
    }

    private var playerDirectory: URL {
        root.appending(path: "Player \(player)", directoryHint: .isDirectory)
    }

    private init(root: URL, player: Int, partnerTitle: String, partnerDetail: String?) {
        self.root = root
        self.player = player
        self.partnerTitle = partnerTitle
        self.partnerDetail = partnerDetail
    }

    static func candidates(for game: Game, games: [Game], paths: StudioPaths) -> [Self] {
        guard game.platform == .threeDS else { return [] }
        let canonicalPaths = StudioPaths(data: paths.data.resolvingSymlinksInPath().standardizedFileURL)
        let partners = games.filter { $0.id != game.id && $0.platform == .threeDS }
            .sorted {
                if $0.title != $1.title { return $0.title < $1.title }
                return $0.id.uuidString < $1.id.uuidString
            }
        let allPartners = [game] + partners
        let byTitle = Dictionary(grouping: allPartners, by: \.title)
        return allPartners.flatMap { partner in
            let first = canonicalPaths.wirelessLinkDirectory(game, with: partner, console: .threeDS)
            let second = canonicalPaths.wirelessLinkDirectory(partner, with: game, console: .threeDS)
            let sameTitle = byTitle[partner.title] ?? []
            let detail = Self.partnerDetail(for: partner, among: sameTitle)
            return [Self(root: first, player: 1, partnerTitle: partner.title, partnerDetail: detail),
                    Self(root: second, player: 2, partnerTitle: partner.title, partnerDetail: detail)]
        }.filter(\.hasOwnedDirectories)
    }

    private static func partnerDetail(for partner: Game, among sameTitle: [Game]) -> String? {
        guard sameTitle.count > 1 else { return nil }
        let filename = partner.url.lastPathComponent
        if sameTitle.filter({ $0.url.lastPathComponent == filename }).count == 1 { return filename }
        let path = partner.url.path
        if sameTitle.filter({ $0.url.path == path }).count == 1 { return path }
        return partner.id.uuidString
    }

    func sdCard() throws -> URL {
        guard hasOwnedDirectories else {
            throw StudioError("这份 3DS 联机玩家目录已变化。请重新打开存档迁移。")
        }
        return try AzaharSDCard.wireless(profile: playerDirectory)
    }

    private var hasOwnedDirectories: Bool {
        let directories = [
            root, playerDirectory,
            playerDirectory.appending(path: "data/azahar-emu", directoryHint: .isDirectory),
            playerDirectory.appending(path: "config/azahar-emu", directoryHint: .isDirectory)
        ]
        return directories.allSatisfy { directory in
            directory.standardizedFileURL.path == directory.resolvingSymlinksInPath().path &&
                (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }
}
