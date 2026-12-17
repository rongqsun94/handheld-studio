import Foundation
import ROMCatalog

public enum SwitchUpdateValidation {
    public enum Issue: LocalizedError, Equatable {
        case wrongBaseTitle, baseGame, addOnOnly, wrongUpdateTitle, missingUpdate

        public var errorDescription: String? {
            switch self {
            case .wrongBaseTitle: "填写的 Title ID 与游戏本体不符。请核对本体编号。"
            case .baseGame: "此文件是游戏本体。请选择这个游戏的更新包。"
            case .addOnOnly: "此文件只包含 DLC。请通过「管理 Switch DLC」导入。"
            case .wrongUpdateTitle: "此更新包属于其他游戏。请选择与当前本体 Title ID 匹配的更新。"
            case .missingUpdate: "此文件没有可识别的游戏更新。请选择这个游戏的更新包。"
            }
        }
    }

    public static func checkBaseTitle(_ titleID: UInt64, game: URL, keys: URL) throws {
        let expected = titleID & ~0x1FFF
        guard expected != 0 else { throw Issue.wrongBaseTitle }
        let identity = SwitchGameIdentification.inspect(game, keys: keys)
        if identity.status == .baseGame, let detected = identity.titleID.flatMap({ UInt64($0, radix: 16) }),
           expected != detected {
            throw Issue.wrongBaseTitle
        }
    }

    @discardableResult
    public static func check(_ input: URL, game: URL, titleID: UInt64, keys: URL) throws -> SwitchUpdateIdentification {
        let token = input.startAccessingSecurityScopedResource()
        defer { if token { input.stopAccessingSecurityScopedResource() } }
        let package = input.standardizedFileURL.resolvingSymlinksInPath()
        guard package.path != game.resolvingSymlinksInPath().standardizedFileURL.path else { throw Issue.baseGame }
        guard let info = SwitchContainerInspection.inspect(package), info.issue == nil,
              (info.contentArchiveCount ?? 0) > 0 else { throw ModernLaunchError.switchUpdateInvalid }
        try checkBaseTitle(titleID, game: game, keys: keys)
        let result = SwitchUpdateIdentification.inspect(package, keys: keys, baseTitleID: titleID & ~0x1FFF)
        switch result {
        case .matchingUpdate, .mixedTitles, .missingHeaderKey, .unreadable: return result
        case .otherTitle: throw Issue.wrongUpdateTitle
        case .baseGame: throw Issue.baseGame
        case .addOnOnly: throw Issue.addOnOnly
        case .missingUpdate: throw Issue.missingUpdate
        }
    }
}
