import Foundation

public enum SwitchUpdateIdentification: String, Codable, Equatable, Sendable {
    case matchingUpdate, mixedTitles, otherTitle, baseGame, addOnOnly, missingUpdate, missingHeaderKey, unreadable

    private static let familyMask = ~UInt64(0x1FFF)

    /// Classifies the encrypted NCA header identities. The emulator still checks the CNMT payload and loads the update.
    public static func inspect(_ archive: URL, keys: URL? = nil, baseTitleID: UInt64) -> Self {
        guard isBaseTitleID(baseTitleID), ["xci", "nsp"].contains(archive.pathExtension.lowercased()) else {
            return .unreadable
        }
        do {
            return classify(try SwitchDLCArchive.headers(in: archive, keys: keys), baseTitleID: baseTitleID)
        } catch SwitchDLCArchive.Issue.noMatchingContent {
            return .missingUpdate
        } catch SwitchDLCArchive.Issue.missingHeaderKey {
            return .missingHeaderKey
        } catch {
            return .unreadable
        }
    }

    static func isBaseTitleID(_ id: UInt64) -> Bool { id != 0 && id & familyMask == id }

    static func classify(_ contents: [(name: String, type: UInt8, titleID: UInt64)], baseTitleID: UInt64) -> Self {
        let known = contents.filter { $0.titleID != 0 }
        let expectedPatch = baseTitleID | 0x800
        let containsOtherTitle = known.contains { $0.titleID & familyMask != baseTitleID }
        if known.contains(where: { $0.type == 1 && $0.titleID == expectedPatch }) {
            return containsOtherTitle ? .mixedTitles : .matchingUpdate
        }
        if containsOtherTitle { return .otherTitle }
        if known.contains(where: { $0.type == 1 && $0.titleID == baseTitleID }),
           known.contains(where: { $0.type == 0 && $0.titleID == baseTitleID }) {
            return .baseGame
        }
        if !known.isEmpty, known.allSatisfy({ $0.titleID & 0x1000 != 0 && ($0.type == 1 || $0.type == 5) }) {
            return .addOnOnly
        }
        return .missingUpdate
    }
}
