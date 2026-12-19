import CryptoKit
import Foundation
import RetroBridge
import ROMCatalog
import Testing
@testable import HandheldStudio

@Suite
struct StateCompatibilityTests {
    @Test
    func exactBuildIsIndependentOfLegacySnapshotRules() {
        let policy = StateCompatibility(buildID: "new", platform: .gba)
        #expect(policy.snapshotMatch("new") == .sameBuild)
        #expect(policy.snapshotMatch("old") == .incompatible)
        #expect(policy.acceptsReplay("new"))
        #expect(!policy.acceptsReplay("old"))
    }

    @Test
    func dsSnapshotsCrossKnownRenderersButReplayRemainsRendererSpecific() {
        let software = "SHA256 digest: d45370254f0c42b5c7a9044aa2af0303b141bc04028370b074c99359ca97952a"
        let olderSoftware = "SHA256 digest: 81ac8a8d0dd97dcea99839c0587b18a2cf42a593e4cb1a59f2b0b7ae7af71852"
        let openGL = "SHA256 digest: eb90145bf9d78f673f7b373ad2bd6e85bc727662bca0472fe830e107a807e652"

        let native = StateCompatibility(buildID: software, platform: .ds)
        #expect(native.snapshotMatch(openGL) == .compatibleBuild)
        #expect(native.acceptsReplay(olderSoftware))
        #expect(!native.acceptsReplay(openGL))

        let scaled = StateCompatibility(buildID: openGL, platform: .ds, dsResolution: .double)
        #expect(scaled.snapshotMatch(software) == .compatibleBuild)
        #expect(!scaled.acceptsReplay(software))

        let unknown = StateCompatibility(buildID: "unknown", platform: .ds, libraryVersion: "1.4.0")
        #expect(unknown.snapshotMatch(software) == .incompatible)
        #expect(!unknown.acceptsReplay(software))
    }

    @Test
    func verifiedUnifiedDSKeepsLegacyReplayCohortsSeparate() {
        let software = "SHA256 digest: d45370254f0c42b5c7a9044aa2af0303b141bc04028370b074c99359ca97952a"
        let migratedClock = "SHA256 digest: 20913ed07e29e7cf1337037047f55510ce28fd4d7d06143406fbb23fa9e83589"
        let openGL = "SHA256 digest: eb90145bf9d78f673f7b373ad2bd6e85bc727662bca0472fe830e107a807e652"
        let native = StateCompatibility(buildID: "unified", platform: .ds, stateFormat: .melonDS,
                                        reviewedDSReplayCore: .unified)
        #expect(native.acceptsReplay(software))
        #expect(native.acceptsReplay(migratedClock))
        #expect(!native.acceptsReplay(openGL))
        let scaled = StateCompatibility(buildID: "unified", platform: .ds, dsResolution: .triple,
                                        stateFormat: .melonDS, reviewedDSReplayCore: .unified)
        #expect(scaled.acceptsReplay(openGL))
        #expect(!scaled.acceptsReplay(software))
        #expect(!scaled.acceptsReplay(migratedClock))
        let unverified = StateCompatibility(buildID: "unknown", platform: .ds, stateFormat: .melonDS)
        #expect(!unverified.acceptsReplay(software))
        #expect(native.snapshotMatch(openGL) == .compatibleBuild)
        let artifacts = CoreStateContractRegistry.replayArtifactsByRenderer["melondsds_unified"]
        for (renderer, policy) in [("software", native), ("opengl", scaled)] {
            for digest in artifacts?[renderer] ?? [] {
                #expect(policy.acceptsReplay("SHA256 digest: \(digest)"))
                #expect(!unverified.acceptsReplay("SHA256 digest: \(digest)"))
            }
        }

        let clock = StateCompatibility(buildID: "clock", platform: .ds, stateFormat: .melonDS,
                                       reviewedDSReplayCore: .clock)
        let specializedOpenGL = StateCompatibility(buildID: "opengl", platform: .ds, dsResolution: .triple,
                                                   stateFormat: .melonDS, reviewedDSReplayCore: .openGL)
        let wrongRenderer = StateCompatibility(buildID: "opengl", platform: .ds, stateFormat: .melonDS,
                                                reviewedDSReplayCore: .openGL)
        #expect(clock.acceptsReplay(migratedClock))
        #expect(!clock.acceptsReplay(openGL))
        #expect(specializedOpenGL.acceptsReplay(openGL))
        #expect(!specializedOpenGL.acceptsReplay(software))
        #expect(!wrongRenderer.acceptsReplay(software))
        #expect(!wrongRenderer.acceptsReplay(openGL))
    }

    @Test
    func dsClockMigrationUsesVerifiedProvenanceAndKeepsReplayRendererSpecific() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cores = root.appending(path: "Cores/\(ROMPlatform.coreArchitecture)")
        let provenance = cores.appending(path: ".provenance")
        try FileManager.default.createDirectory(at: provenance, withIntermediateDirectories: true)
        let library = cores.appending(path: "melondsds_clock_libretro.dylib")
        let raw = "2853b56ebc02fdf1d79aeeeacf973721f1af61045245d3905a12521826d11450"
        let signed = "20913ed07e29e7cf1337037047f55510ce28fd4d7d06143406fbb23fa9e83589"
        let rawID = "SHA256 digest: \(raw)"
        let signedID = "SHA256 digest: \(signed)"
        let oldClockID = "SHA256 digest: d45370254f0c42b5c7a9044aa2af0303b141bc04028370b074c99359ca97952a"
        let oldOpenGLID = "SHA256 digest: eb90145bf9d78f673f7b373ad2bd6e85bc727662bca0472fe830e107a807e652"
        let buildKey = "70ffc1d90d5ac4ada0882d0247e54973b0dc639a2aaf8326ba1a7a2187e9f9bf"
        let inputs = ["recipe": ["build-melonds.sh", "--clock"]]
        let recordURL = provenance.appending(path: "melondsds_clock.json")
        var record: [String: Any] = [
            "schemaVersion": 1, "platform": "macOS", "architecture": ROMPlatform.coreArchitecture,
            "core": "melondsds_clock", "buildKey": "unknown", "inputs": inputs,
            "sha256": [library.lastPathComponent: raw],
        ]

        let withoutReceipt = StateCompatibility(buildID: rawID, platform: .ds,
                                                 verifiedDSClock: StateCompatibility.verifiedDSClockBuild(at: library, buildID: rawID))
        #expect(withoutReceipt.snapshotMatch(oldClockID) == .incompatible)
        #expect(!withoutReceipt.acceptsReplay(oldClockID))
        try JSONSerialization.data(withJSONObject: record).write(to: recordURL)
        #expect(!StateCompatibility.verifiedDSClockBuild(at: library, buildID: rawID))
        record["buildKey"] = buildKey
        try JSONSerialization.data(withJSONObject: record).write(to: recordURL)
        #expect(StateCompatibility.verifiedDSClockBuild(at: library, buildID: rawID))
        #expect(!StateCompatibility.verifiedDSClockBuild(at: library, buildID: signedID))
        #expect(!StateCompatibility.verifiedDSClockBuild(at: library, buildID: "unknown"))

        let manifest: [String: Any] = [
            "schemaVersion": 1, "platform": "macOS", "architecture": ROMPlatform.coreArchitecture,
            "cores": [["core": "melondsds_clock", "inputs": inputs, "buildKey": buildKey, "bundledSHA256": signed]],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: root.appending(path: "CoreProvenance.json"))
        let release = StateCompatibility(buildID: signedID, platform: .ds,
                                          verifiedDSClock: StateCompatibility.verifiedDSClockBuild(at: library, buildID: signedID))
        #expect(release.snapshotMatch(oldClockID) == .compatibleBuild)
        #expect(release.snapshotMatch(oldOpenGLID) == .compatibleBuild)
        #expect(release.snapshotMatch(rawID) == .compatibleBuild)
        #expect(release.acceptsReplay(oldClockID))
        #expect(!release.acceptsReplay(oldOpenGLID))

        let scaled = StateCompatibility(buildID: oldOpenGLID, platform: .ds, dsResolution: .triple)
        #expect(scaled.snapshotMatch(signedID) == .compatibleBuild)
        #expect(!scaled.acceptsReplay(signedID))
    }

    @Test
    func mgbaLegacyCompatibilityRequiresPatchedVersionAndDoesNotGrantReplay() {
        let legacy = "SHA256 digest: 66cceab1b4b0f818e2a9076afb8a60143ba6cfa3a279e8369f03f225c281d254"
        let patchedVersion = "0.11-1-0756cfb+cheat-reset1+rtc1"
        let unenhanced = StateCompatibility(buildID: "new", platform: .gba, libraryVersion: patchedVersion)
        #expect(unenhanced.snapshotMatch(legacy) == .incompatible)

        let enhanced = StateCompatibility(buildID: "new", platform: .gba, libraryVersion: patchedVersion, enhanced: true)
        #expect(enhanced.snapshotMatch(legacy) == .compatibleBuild)
        #expect(!enhanced.acceptsReplay(legacy))
        let unrelated = StateCompatibility(buildID: "new", platform: .gba,
                                            libraryVersion: "0.11-1-1234567+cheat-reset1", enhanced: true)
        #expect(unrelated.snapshotMatch(legacy) == .incompatible)
    }

    @Test
    func malformedManifestCannotPromoteVersionMarkers() {
        let version = "0.11-1-0756cfb+cheat-reset1+rtc1"
        let legacy = "SHA256 digest: 66cceab1b4b0f818e2a9076afb8a60143ba6cfa3a279e8369f03f225c281d254"
        let declared = CoreArtifactProvenance.NativeContract.declared(stateFormat: .mgba, capabilities: 7)
        let receipted = StateCompatibility(buildID: "new", platform: .gba, libraryVersion: version, enhanced: true,
                                           stateFormat: .mgba, native: declared)
        #expect(receipted.snapshotMatch(legacy) == .compatibleBuild)
        #expect(receipted.snapshotMatch("another build", stateFormat: .mgba) == .compatibleBuild)
        let unreceipted = StateCompatibility(buildID: "new", platform: .gba, libraryVersion: version, enhanced: true,
                                             native: declared)
        #expect(unreceipted.snapshotMatch(legacy) == .compatibleBuild)
        #expect(unreceipted.snapshotMatch("another build", stateFormat: .mgba) == .incompatible)

        let malformed = StateCompatibility(buildID: "new", platform: .gba, libraryVersion: version, enhanced: true,
                                           pinnedStockMGBA: "pinned stock", native: .invalid)
        #expect(!StateCompatibility.usesReversibleMGBABuild(version, native: .invalid))
        #expect(malformed.snapshotMatch(legacy) == .incompatible)
        #expect(malformed.snapshotMatch("pinned stock") == .incompatible)
        #expect(malformed.snapshotMatch("new") == .sameBuild)
        #expect(malformed.acceptsReplay("new"))
    }

    @Test
    func pinnedStockMGBARequiresMatchingProvenanceAndBytes() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "Cores/\(ROMPlatform.coreArchitecture)")
        let recordFolder = folder.appending(path: ".provenance")
        try FileManager.default.createDirectory(at: recordFolder, withIntermediateDirectories: true)
        let library = folder.appending(path: "mgba_libretro.dylib")
        let original = Data([1, 2, 3])
        try original.write(to: library)
        let digest = SHA256.hash(data: original)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let inputs = ["source": ["https://github.com/libretro/mgba.git", "0756cfb071bf1031b60777cfa02efa360a015c32"]]
        let record: [String: Any] = [
            "schemaVersion": 1, "platform": "macOS", "architecture": ROMPlatform.coreArchitecture, "core": "mgba",
            "inputs": inputs, "sha256": [library.lastPathComponent: hex],
        ]
        #expect(StateCompatibility.verifiedStockMGBABuild(at: library) == nil)
        try JSONSerialization.data(withJSONObject: record).write(to: recordFolder.appending(path: "mgba.json"))
        #expect(StateCompatibility.verifiedStockMGBABuild(at: library) == digest.description)

        let policy = StateCompatibility(buildID: "new", platform: .gba,
                                        libraryVersion: "0.11-1-0756cfb+cheat-reset1", enhanced: true,
                                        pinnedStockMGBA: digest.description)
        #expect(policy.snapshotMatch(digest.description) == .compatibleBuild)
        #expect(!policy.acceptsReplay(digest.description))

        try Data([4]).write(to: library)
        #expect(StateCompatibility.verifiedStockMGBABuild(at: library) == nil)

        try FileManager.default.removeItem(at: recordFolder)
        try original.write(to: library)
        let manifest: [String: Any] = [
            "schemaVersion": 1, "platform": "macOS", "architecture": ROMPlatform.coreArchitecture,
            "cores": [["core": "mgba", "inputs": inputs, "bundledSHA256": hex]],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: root.appending(path: "CoreProvenance.json"))
        #expect(StateCompatibility.verifiedStockMGBABuild(at: library) == digest.description)
    }

    @Test
    func azaharRebindRequiresKnownStateVersionAndKeepsLegacyRendererSupport() {
        let version = "2127.1.1+state-workers1+save-roots1+camera1+stereo1+cheats1+motion1+state-stream1+host-clock1"
        let oldRenderer = "SHA256 digest: 6187b5744a072809ff1a0fc496ff077066005f53ecaccff038218d7ea351a340"
        let oldState = "SHA256 digest: 40530e001c8ec5b516460dbc6ac47f3df1bc48b85cbc2dd2e4f011956038514c"
        let older = StateCompatibility(buildID: "new", platform: .threeDS, libraryVersion: version, enhanced: true)
        #expect(!older.allowsThreeDSROMRebind)
        #expect(older.snapshotMatch(oldRenderer) == .compatibleBuild)
        #expect(older.snapshotMatch(oldState) == .compatibleBuild)

        let rebind = StateCompatibility(buildID: "new", platform: .threeDS,
                                        libraryVersion: version + "+rom-rebind1", enhanced: true)
        #expect(rebind.allowsThreeDSROMRebind)
        #expect(rebind.snapshotMatch(oldRenderer) == .compatibleBuild)
        #expect(!rebind.acceptsReplay(oldRenderer))

        let unknown = StateCompatibility(buildID: "new", platform: .threeDS,
                                         libraryVersion: "2127.1.2+rom-rebind1", enhanced: true)
        #expect(!unknown.allowsThreeDSROMRebind)
        #expect(unknown.snapshotMatch(oldRenderer) == .incompatible)
        #expect(unknown.snapshotMatch(oldState) == .incompatible)
    }

    @Test
    func azaharRebindHonorsTheDeclaredCapabilityAndFormat() {
        let marker = "2127.1.1+state-workers1+save-roots1+camera1+stereo1+cheats1+motion1+state-stream1+host-clock1+rom-rebind1"
        let oldRenderer = "SHA256 digest: 404a74325b4855c349a5f7f0c3676f586690f7c78456a7205cd77d3cf9c15f51"
        let states: UInt64 = 1 << 11
        let statesAndRebind = states | (1 << 17)

        let missing = StateCompatibility(buildID: "current", platform: .threeDS, libraryVersion: marker, stateFormat: .azahar,
                                         native: .declared(stateFormat: .azahar, capabilities: states))
        #expect(!missing.allowsThreeDSROMRebind)
        #expect(missing.snapshotMatch("current") == .sameBuild)
        #expect(missing.snapshotMatch(oldRenderer) == .compatibleBuild)
        #expect(!missing.acceptsReplay(oldRenderer))
        let markerOnly = StateCompatibility(buildID: "current", platform: .threeDS, libraryVersion: marker,
                                            native: .declared(stateFormat: .azahar, capabilities: states))
        #expect(!markerOnly.allowsThreeDSROMRebind)

        let supportsRebind = CoreArtifactProvenance.NativeContract.declared(stateFormat: .azahar, capabilities: statesAndRebind)
        let withReceipt = StateCompatibility(buildID: "current", platform: .threeDS, stateFormat: .azahar, native: supportsRebind)
        #expect(withReceipt.allowsThreeDSROMRebind)
        let historical = StateCompatibility(buildID: "current", platform: .threeDS, libraryVersion: marker, native: supportsRebind)
        #expect(historical.allowsThreeDSROMRebind)
        let unknown = StateCompatibility(buildID: "current", platform: .threeDS, libraryVersion: "unreviewed", native: supportsRebind)
        #expect(!unknown.allowsThreeDSROMRebind)

        for contract: CoreArtifactProvenance.NativeContract in [
            .declared(stateFormat: nil, capabilities: statesAndRebind),
            .declared(stateFormat: .mgba, capabilities: statesAndRebind),
            .invalid,
        ] {
            let rejected = StateCompatibility(buildID: "current", platform: .threeDS, libraryVersion: marker, native: contract)
            #expect(!rejected.allowsThreeDSROMRebind)
            #expect(rejected.snapshotMatch("current") == .sameBuild)
        }
    }

    @Test
    func verifiedUnifiedAzaharSoftwareAdoptsThePreviousSoftwareStateCohort() {
        let version = "2127.1.1+state-workers1+save-roots1+camera1+stereo1+vk1+textures1+cheats1+motion1+state-stream1+host-clock1+rom-rebind1"
        let oldSoftwareState = "SHA256 digest: 40530e001c8ec5b516460dbc6ac47f3df1bc48b85cbc2dd2e4f011956038514c"
        let oldRenderer = "SHA256 digest: 404a74325b4855c349a5f7f0c3676f586690f7c78456a7205cd77d3cf9c15f51"
        let native = CoreArtifactProvenance.NativeContract.declared(stateFormat: .azahar, capabilities: 1 << 11)
        let software = StateCompatibility(buildID: "unified", platform: .threeDS, libraryVersion: version, enhanced: true,
                                          stateFormat: .azahar, verifiedUnifiedAzaharSoftware: true, native: native)
        #expect(software.snapshotMatch(oldSoftwareState) == .compatibleBuild)
        #expect(!software.acceptsReplay(oldSoftwareState))
        #expect(software.snapshotMatch(oldRenderer) == .compatibleBuild)

        let missingReceipt = StateCompatibility(buildID: "unified", platform: .threeDS, libraryVersion: version, enhanced: true,
                                                verifiedUnifiedAzaharSoftware: true, native: native)
        #expect(missingReceipt.snapshotMatch(oldSoftwareState) == .incompatible)

        let vulkan = StateCompatibility(buildID: "unified", platform: .threeDS, libraryVersion: version, enhanced: true,
                                        stateFormat: .azahar, native: native)
        #expect(vulkan.snapshotMatch(oldSoftwareState) == .incompatible)
        #expect(vulkan.snapshotMatch(oldRenderer) == .compatibleBuild)
    }

    @Test
    func malformedManifestKeepsReviewedRendererAndReplayDigests() {
        let software = "SHA256 digest: 404a74325b4855c349a5f7f0c3676f586690f7c78456a7205cd77d3cf9c15f51"
        let vulkan = "SHA256 digest: 5c7b8985dfc420d9087555958253dbfeb9746cd3ea119c00174b0ce22ec946c2"
        let version = "2127.1.1+state-workers1+save-roots1+camera1+stereo1+cheats1+motion1+state-stream1+host-clock1+rom-rebind1"
        let unknown = StateCompatibility(buildID: "unknown", platform: .threeDS, libraryVersion: version, enhanced: true, native: .invalid)
        #expect(!unknown.allowsThreeDSROMRebind)
        #expect(unknown.snapshotMatch(vulkan) == .incompatible)
        let azahar = StateCompatibility(buildID: software, platform: .threeDS, libraryVersion: version, enhanced: true, native: .invalid)
        #expect(!azahar.allowsThreeDSROMRebind)
        #expect(azahar.snapshotMatch(vulkan) == .compatibleBuild)
        #expect(!azahar.acceptsReplay(vulkan))

        let dsSoftware = "SHA256 digest: d45370254f0c42b5c7a9044aa2af0303b141bc04028370b074c99359ca97952a"
        let oldDSSoftware = "SHA256 digest: 81ac8a8d0dd97dcea99839c0587b18a2cf42a593e4cb1a59f2b0b7ae7af71852"
        let dsOpenGL = "SHA256 digest: eb90145bf9d78f673f7b373ad2bd6e85bc727662bca0472fe830e107a807e652"
        let ds = StateCompatibility(buildID: dsSoftware, platform: .ds, native: .invalid)
        #expect(ds.snapshotMatch(dsOpenGL) == .compatibleBuild)
        #expect(ds.acceptsReplay(oldDSSoftware))
        #expect(!ds.acceptsReplay(dsOpenGL))
    }

    @Test
    func rebuiltAzaharSnapshotsCrossRenderersAndReleaseSigning() {
        let software = [
            "SHA256 digest: cf4fd5b92655f971d388ce8f2d550538e0f7c4954c820034733443a0f7bb4aa1",
            "SHA256 digest: 404a74325b4855c349a5f7f0c3676f586690f7c78456a7205cd77d3cf9c15f51",
            "SHA256 digest: 3f55743f8dbe0d9774cc9925e436a90b676e3abb0e2bd0a25b3789f1b409f90d",
        ]
        let vulkan = [
            "SHA256 digest: 6c8e098023aa30268a932ab23a9144d31f677c5e1745b183085297a9787d7843",
            "SHA256 digest: 5c7b8985dfc420d9087555958253dbfeb9746cd3ea119c00174b0ce22ec946c2",
            "SHA256 digest: 81afe84b0d378476d4a2117d93fe95ef86a9b4974889d7b315a0848fa4ef0c98",
        ]
        for softwareID in software {
            let softwarePolicy = StateCompatibility(buildID: softwareID, platform: .threeDS)
            for vulkanID in vulkan {
                let vulkanPolicy = StateCompatibility(buildID: vulkanID, platform: .threeDS)
                #expect(softwarePolicy.snapshotMatch(vulkanID) == .compatibleBuild)
                #expect(vulkanPolicy.snapshotMatch(softwareID) == .compatibleBuild)
                #expect(!softwarePolicy.acceptsReplay(vulkanID))
                #expect(!vulkanPolicy.acceptsReplay(softwareID))
            }
            #expect(softwarePolicy.snapshotMatch("unknown") == .incompatible)
        }
    }
}

@Suite
struct LegacyDSMigrationTests {
    private static let legacyDSCores = ProcessInfo.processInfo.environment["HANDHELD_DS_LEGACY_CORES"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
    }

    @Test(.enabled(if: legacyDSCores != nil)) @MainActor
    func dsClockMigrationLoadsSignedLegacySnapshotInRuntime() async throws {
        let legacyCore = try #require(Self.legacyDSCores).appending(path: "melondsds_clock_libretro.dylib")
        let fixture = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/quina.nds")
        let data = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: data) }
        let paths = StudioPaths(data: data)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([fixture]))
        let save = paths.gameDirectory(game)
        try FileManager.default.createDirectory(at: paths.system, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: save, withIntermediateDirectories: true)

        let oldID = SHA256.hash(data: try Data(contentsOf: legacyCore)).description
        try #require(oldID == "SHA256 digest: d45370254f0c42b5c7a9044aa2af0303b141bc04028370b074c99359ca97952a")
        let newCore = try paths.dsCore(resolution: .native)
        let newID = SHA256.hash(data: try Data(contentsOf: newCore)).description

        let bytes: Data
        do {
            var error = [CChar](repeating: 0, count: 1024)
            let session = try #require(rb_create(legacyCore.path, fixture.path, paths.system.path, save.path,
                                                  &error, error.count))
            defer { rb_destroy(session) }
            for _ in 0..<60 { try #require(rb_run(session)) }
            let size = rb_state_size(session)
            try #require(size > 0)
            var state = Data(count: size)
            try #require(state.withUnsafeMutableBytes { rb_save_state(session, $0.baseAddress, size) })
            bytes = state
        }
        let legacy = Snapshot(coreID: oldID, romID: SHA256.hash(data: try Data(contentsOf: fixture)).description,
                              date: .now, bytes: bytes, preview: nil)
        try SnapshotStore.write(legacy, to: save.appending(path: "Slot 1.state"))

        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        #expect(runtime.slots.map(\.id) == [1])
        try await runtime.loadSnapshot(1)
        try await runtime.saveSnapshot(2)
        let migrated = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: save.appending(path: "Slot 2.state")))
        #expect(migrated.coreID == newID)
        #expect(migrated.coreStateFormat == .melonDS)
    }
}
