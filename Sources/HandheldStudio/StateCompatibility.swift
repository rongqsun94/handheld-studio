import CryptoKit
import Foundation
import StudioCoreSupport

// New snapshots carry the verified state format separately from the exact binary digest.
// Untagged snapshots and input replays keep their established digest-based rules.
struct StateCompatibility: Sendable {
    private typealias Legacy = CoreStateContractRegistry.Legacy

    enum SnapshotMatch: Equatable {
        case sameBuild
        case compatibleBuild
        case incompatible
    }

    enum ReviewedDSReplayCore: String {
        case unified = "melondsds_unified"
        case clock = "melondsds_clock"
        case openGL = "melondsds_opengl"

        func supports(_ resolution: DSResolution) -> Bool {
            switch self {
            case .unified: true
            case .clock: resolution == .native
            case .openGL: resolution != .native
            }
        }
    }

    let buildID: String
    let stateFormat: CoreStateFormat?
    let allowsThreeDSROMRebind: Bool
    private let compatibleSnapshotBuilds: Set<String>
    private let compatibleReplayBuilds: Set<String>

    init(buildID: String, platform: Platform? = nil, dsResolution: DSResolution = .native,
         libraryVersion: String? = nil, enhanced: Bool = false, pinnedStockMGBA: String? = nil,
         verifiedDSClock: Bool = false, stateFormat: CoreStateFormat? = nil, reviewedDSReplayCore: ReviewedDSReplayCore? = nil,
         verifiedUnifiedAzaharSoftware: Bool = false, native: CoreArtifactProvenance.NativeContract = .absent) {
        self.buildID = buildID
        let platformFormat: CoreStateFormat? = switch platform {
        case .gb, .gbc, .gba: .mgba
        case .ds: .melonDS
        case .threeDS: .azahar
        default: nil
        }
        self.stateFormat = platformFormat == stateFormat ? stateFormat : nil

        let legacyVersion = native.permitsVersionMarkers ? libraryVersion : nil
        let rebindVersion = legacyVersion.flatMap { version -> String? in
            guard version.hasSuffix(Self.azaharROMRebindSuffix) else { return nil }
            return String(version.dropLast(Self.azaharROMRebindSuffix.count))
        }
        let knownAzaharRebind = self.stateFormat == .azahar ||
            rebindVersion.map(Self.streamingAzaharStateVersions.contains) == true
        switch native {
        case .absent:
            allowsThreeDSROMRebind = platform == .threeDS && knownAzaharRebind
        case .invalid:
            allowsThreeDSROMRebind = false
        case .declared(let format, let capabilities):
            allowsThreeDSROMRebind = platform == .threeDS && knownAzaharRebind &&
                format == .azahar && capabilities & Self.azaharROMRebindCapability != 0
        }

        let migratedDSClock = dsResolution == .native && verifiedDSClock &&
            Legacy.migratedDSClockBuildIDs.contains(buildID)
        var snapshots: Set<String> = []
        if platform == .ds, self.stateFormat == .melonDS || Self.compatibleDSStateIDs.contains(buildID) || migratedDSClock {
            snapshots.formUnion(Self.compatibleDSStateIDs)
            snapshots.formUnion(Legacy.migratedDSClockBuildIDs)
        }
        // Same-backup snapshots can cross legacy renderers independently of ROM rebinding.
        if platform == .threeDS,
           Legacy.azaharRendererSnapshotBuildIDs.contains(buildID) ||
            legacyVersion.map(Self.streamingAzaharStateVersions.contains) == true || knownAzaharRebind {
            snapshots.formUnion(Legacy.azaharRendererSnapshotBuildIDs)
        }
        if platform == .threeDS, self.stateFormat == .azahar, verifiedUnifiedAzaharSoftware {
            snapshots.formUnion(Legacy.azaharSnapshotBuildIDs)
        }
        if enhanced, let version = legacyVersion {
            snapshots.formUnion(Self.enhancedLegacySnapshotBuilds(version))
            if platform?.cable != nil, Self.usesReversibleMGBABuild(version), let pinnedStockMGBA {
                snapshots.insert(pinnedStockMGBA)
            }
        }
        compatibleSnapshotBuilds = snapshots

        let replayBuilds = dsResolution == .native ? Legacy.dsSoftwareReplayBuildIDs : Legacy.dsOpenGLReplayBuildIDs
        // A reviewed compatible core can join only the replay cohort for the renderer in use.
        let reviewedDS = self.stateFormat == .melonDS && reviewedDSReplayCore?.supports(dsResolution) == true
        if platform == .ds, replayBuilds.contains(buildID) || migratedDSClock || reviewedDS {
            var compatible = dsResolution == .native ? replayBuilds.union(Legacy.migratedDSClockBuildIDs) : replayBuilds
            if reviewedDS, let reviewedDSReplayCore {
                let renderer = dsResolution == .native ? "software" : "opengl"
                let artifacts = CoreStateContractRegistry.replayArtifactsByRenderer[reviewedDSReplayCore.rawValue]?[renderer] ?? []
                compatible.formUnion(artifacts.map { "SHA256 digest: \($0)" })
            }
            compatibleReplayBuilds = compatible
        } else {
            compatibleReplayBuilds = []
        }
    }

    func snapshotMatch(_ recordedBuildID: String, stateFormat recordedStateFormat: CoreStateFormat? = nil) -> SnapshotMatch {
        if recordedBuildID == buildID { return .sameBuild }
        if let recordedStateFormat {
            return stateFormat == recordedStateFormat ? .compatibleBuild : .incompatible
        }
        return compatibleSnapshotBuilds.contains(recordedBuildID) ? .compatibleBuild : .incompatible
    }

    func acceptsReplay(_ recordedBuildID: String) -> Bool {
        recordedBuildID == buildID || compatibleReplayBuilds.contains(recordedBuildID)
    }

    private static func enhancedLegacySnapshotBuilds(_ version: String) -> Set<String> {
        var compatible: Set<String> = []
        if usesReversibleMGBABuild(version) {
            compatible.formUnion(Legacy.mgbaSnapshotBuildIDs)
        }
        var stateVersion = version
        for suffix in [azaharROMRebindSuffix, "+host-clock1", "+state-stream1", "+motion1"]
            where stateVersion.hasSuffix(suffix) {
            stateVersion.removeLast(suffix.count)
        }
        if stateVersion == "2127.1.1+state-workers1+save-roots1" ||
            stateVersion == "2127.1.1+state-workers1+save-roots1+camera1" ||
            stateVersion == "2127.1.1+state-workers1+save-roots1+camera1+stereo1" ||
            stateVersion == "2127.1.1+state-workers1+save-roots1+camera1+stereo1+cheats1" {
            compatible.formUnion(Legacy.azaharSnapshotBuildIDs)
        }
        return compatible
    }

    static func usesReversibleMGBABuild(_ version: String, native: CoreArtifactProvenance.NativeContract = .absent) -> Bool {
        native.permitsVersionMarkers && version.contains("-0756cfb") && version.split(separator: "+").contains("cheat-reset1")
    }

    // The pinned, unpatched mGBA and the reversible-cheat build share the state
    // format. Match the recorded artifact bytes before granting that compatibility.
    static func verifiedStockMGBABuild(at library: URL) -> String? {
        guard library.lastPathComponent == "mgba_libretro.dylib",
              let bytes = try? Data(contentsOf: library, options: .mappedIfSafe) else { return nil }
        let fingerprint = SHA256.hash(data: bytes)
        guard CoreArtifactProvenance.verified(at: library, digest: fingerprint)?.isPinnedStockMGBA == true else { return nil }
        return fingerprint.description
    }

    // These exact artifacts restored 0.86.3 clock and OpenGL states. The
    // production caller supplies the digest of the library selected for launch.
    static func verifiedDSClockBuild(at library: URL, buildID: String) -> Bool {
        guard library.lastPathComponent == "melondsds_clock_libretro.dylib",
              Legacy.migratedDSClockBuildIDs.contains(buildID) else { return false }
        return CoreArtifactProvenance.verified(at: library, buildID: buildID)?.isMigratedDSClock == true
    }

    private static let streamingAzaharStateVersions: Set<String> = [
        "2127.1.1+state-workers1+save-roots1+camera1+stereo1+cheats1+motion1+state-stream1",
        "2127.1.1+state-workers1+save-roots1+camera1+stereo1+vk1+textures1+cheats1+motion1+state-stream1",
        "2127.1.1+state-workers1+save-roots1+camera1+stereo1+cheats1+motion1+state-stream1+host-clock1",
        "2127.1.1+state-workers1+save-roots1+camera1+stereo1+vk1+textures1+cheats1+motion1+state-stream1+host-clock1"
    ]
    private static let azaharROMRebindSuffix = "+rom-rebind1"
    // STUDIO_CORE_CAP_3DS_STATE_REBIND is not imported by Swift's Clang importer.
    private static let azaharROMRebindCapability: UInt64 = 1 << 17
    // States can cross renderer builds. Replays also depend on the original renderer.
    private static let compatibleDSStateIDs = Legacy.dsSoftwareReplayBuildIDs.union(Legacy.dsOpenGLReplayBuildIDs)
}
