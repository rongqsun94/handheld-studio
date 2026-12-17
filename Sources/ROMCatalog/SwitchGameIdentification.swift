import Foundation

public struct SwitchGameIdentification: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Equatable, Sendable {
        case baseGame, standaloneProgram, programOnly, missingHeaderKey, unreadable, noBaseGame, ambiguous, unsupported
    }

    public let status: Status
    public let titleID: String?

    private init(_ status: Status, titleID: String? = nil) {
        self.status = status
        self.titleID = titleID
    }

    public static func inspect(_ url: URL, keys: URL? = nil) -> Self {
        let fileExtension = url.pathExtension.lowercased()
        guard ["xci", "nsp", "nca"].contains(fileExtension) else { return Self(.unsupported) }
        guard url.isFileURL else { return Self(.unreadable) }

        let scopedAccess = url.startAccessingSecurityScopedResource()
        defer { if scopedAccess { url.stopAccessingSecurityScopedResource() } }
        if let container = SwitchContainerInspection.inspect(url) {
            if container.issue == .emptyContent { return Self(.noBaseGame) }
            guard container.issue == nil else { return Self(.unreadable) }
            if container.hasStandaloneProgram == true {
                return Self(.standaloneProgram, titleID: container.standaloneTitleID)
            }
        }

        do {
            let headers = try SwitchDLCArchive.headers(in: url, keys: keys, allowDirectNCA: true)
            let programs = Set(headers.filter { $0.type == 0 && $0.titleID != 0 }.map(\.titleID))
            guard !programs.isEmpty else { return Self(.noBaseGame) }

            // The DLC helper folds updates into families. A base identity requires the exact
            // base Program and matching Meta headers.
            let familyMask = ~UInt64(0x1FFF)
            let families = Set(programs.map { $0 & familyMask })
            guard families.count == 1, let family = families.first else { return Self(.ambiguous) }
            let metadata = Set(headers.filter { $0.type == 1 }.map(\.titleID))
            if metadata.isEmpty {
                guard programs.count == 1, let program = programs.first else { return Self(.ambiguous) }
                return Self(.programOnly, titleID: String(format: "%016llX", program))
            }
            guard metadata.allSatisfy({ $0 == 0 || $0 & familyMask == family }) else { return Self(.ambiguous) }
            guard family != 0, programs.contains(family), metadata.contains(family) else { return Self(.noBaseGame) }
            return Self(.baseGame, titleID: String(format: "%016llX", family))
        } catch SwitchDLCArchive.Issue.missingHeaderKey {
            return Self(.missingHeaderKey)
        } catch SwitchDLCArchive.Issue.noMatchingContent {
            return Self(.noBaseGame)
        } catch {
            return Self(.unreadable)
        }
    }
}
