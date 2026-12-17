import Foundation
import ModernPlatforms
import ROMCatalog

enum SwitchAddOnImport {
    static let extensions = ["nsp", "xci", "nsz", "xcz"]

    static func update(_ source: URL, game: URL, titleID: UInt64, keys: URL, paths: StudioPaths)
        throws -> (archive: URL, identification: SwitchUpdateIdentification) {
        let imported = try ROMArchiveImport.prepareSwitchAddOn(source, in: storage(in: paths)) { candidate, compressed in
            let identification = try SwitchUpdateValidation.check(candidate, game: game, titleID: titleID, keys: keys)
            if compressed {
                switch identification {
                case .missingHeaderKey: throw SwitchDLCArchive.Issue.missingHeaderKey
                case .unreadable: throw SwitchDLCArchive.Issue.unreadableHeader
                case .matchingUpdate, .mixedTitles: break
                default: throw SwitchUpdateValidation.Issue.missingUpdate
                }
            }
            return identification
        }
        return (imported.archive, imported.contents)
    }

    static func dlc(_ source: URL, game: URL, titleID: UInt64, keys: URL, requireDLCOnly: Bool, paths: StudioPaths)
        throws -> (archive: URL, entries: [SwitchDLCArchive.Entry]) {
        let imported = try ROMArchiveImport.prepareSwitchAddOn(source, in: storage(in: paths)) { candidate, compressed in
            let archive = candidate.standardizedFileURL.resolvingSymlinksInPath()
            guard archive != game.standardizedFileURL.resolvingSymlinksInPath() else {
                throw StudioError("请选择单独的 DLC 包。这个文件是游戏本体。")
            }
            if compressed { try SwitchUpdateValidation.checkBaseTitle(titleID, game: game, keys: keys) }
            return try SwitchDLCArchive.inspect(archive, keys: keys, titleID: titleID, requireDLCOnly: requireDLCOnly)
        }
        return (imported.archive, imported.contents)
    }

    private static func storage(in paths: StudioPaths) -> URL {
        paths.data.appending(path: "Imported Switch Add-Ons", directoryHint: .isDirectory)
    }
}
