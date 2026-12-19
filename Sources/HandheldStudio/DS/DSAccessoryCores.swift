import Foundation
import RetroBridge

struct DSAccessoryCores: Sendable {
    static let legacyName = "melondsds_infrared_libretro.dylib"

    enum Mode: CaseIterable, Hashable, Sendable {
        case link, downloadPlay, pocketWalker
    }

    private let selected: [Mode: URL]

    init(candidates: [URL]) {
        var selected: [Mode: URL] = [:]
        for candidate in candidates {
            let support = rb_probe_ds_accessories(candidate.path)
            if selected[.link] == nil, support.localLink, support.infrared { selected[.link] = candidate }
            if selected[.downloadPlay] == nil, support.downloadPlay { selected[.downloadPlay] = candidate }
            if selected[.pocketWalker] == nil, support.infrared { selected[.pocketWalker] = candidate }
            if selected.count == Mode.allCases.count { break }
        }
        self.selected = selected
    }

    init(paths: StudioPaths) {
        self.init(candidates: paths.dsAccessoryCoreCandidates())
    }

    subscript(mode: Mode) -> URL? { selected[mode] }

    func require(_ mode: Mode) throws -> URL {
        guard let core = self[mode] else {
            throw MacLaunchError.missingDSAccessoryCore
        }
        return core
    }
}
