import CryptoKit
import Foundation
import ROMCatalog
import StudioCoreSupport
import Testing
@testable import HandheldStudio

extension RuntimeTests {
    @Test(.enabled(if: ROMPlatform.coreArchitecture == "arm64" &&
                       ProcessInfo.processInfo.environment["HANDHELD_MGBA_PREVIOUS_CORES"] != nil)) @MainActor
    func portableMGBASnapshotsSurviveReaderCoreConsolidation() async throws {
        let previous = try #require(ProcessInfo.processInfo.environment["HANDHELD_MGBA_PREVIOUS_CORES"])
        try await verifyMGBASnapshotMigration(from: previous, oldFormat: .mgba)
    }

    @Test(.enabled(if: ROMPlatform.coreArchitecture == "arm64" &&
                       ProcessInfo.processInfo.environment["HANDHELD_MGBA_V0863_CORES"] != nil)) @MainActor
    func releasedMGBASnapshotsWithoutStateFormatSurviveUpgrade() async throws {
        let previous = try #require(ProcessInfo.processInfo.environment["HANDHELD_MGBA_V0863_CORES"])
        try await verifyMGBASnapshotMigration(from: previous, oldFormat: nil,
            expectedOldDigest: "SHA256 digest: ee1b777ebfdad5cbde75415feba369f2e02441c33c9a09ae42366866e9625734")
    }

    @MainActor
    private func verifyMGBASnapshotMigration(from previousPath: String, oldFormat: CoreStateFormat?,
                                             expectedOldDigest: String? = nil) async throws {
        let environment = ProcessInfo.processInfo.environment
        let originalDirectory = environment["HANDHELD_CORES"]
        defer { setPortableCoreDirectory(originalDirectory) }
        let mergedCore = try StudioPaths().core("mgba_cheats_libretro.dylib")
        let previousCore = URL(fileURLWithPath: previousPath).appending(path: mergedCore.lastPathComponent)
        let oldDigest = SHA256.hash(data: try Data(contentsOf: previousCore, options: .mappedIfSafe)).description
        let newDigest = SHA256.hash(data: try Data(contentsOf: mergedCore, options: .mappedIfSafe)).description
        if let expectedOldDigest { try #require(oldDigest == expectedOldDigest) }
        try #require(oldDigest != newDigest)

        let root = FileManager.default.temporaryDirectory.appending(path: "handheld-mgba-core-upgrade-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixtureDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: ".build/fixtures")
        let paths = StudioPaths(data: root.appending(path: "Library"))
        let library = Library(paths: paths)
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        let input = InputReplay.Frame(buttons: RetroButton.start.mask, touchX: 0, touchY: 0, touchDown: false)

        let fixtures: [(String, Platform)] = [
            ("dmg-acid2.gb", .gb), ("conways-conquerors.gbc", .gbc), ("varooom-3d.gba", .gba),
        ]
        for (name, platform) in fixtures {
            let fixture = fixtureDirectory.appending(path: name)
            let game = try #require(try library.insert([fixture]))
            try #require(game.platform == platform, Comment(rawValue: name))
            let saves = paths.gameDirectory(game)
            let save = saves.appending(path: "Slot 1.state")
            let replay = root.appending(path: "\(name).hhinput")
            setPortableCoreDirectory(previousPath)
            try await runtime.openInBackground(game)
            try await waitForPortableCoreFrames(runtime)
            runtime.togglePause()
            try await runtime.saveSnapshot(1)
            let old = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: save))
            try #require(old.coreID == oldDigest, Comment(rawValue: name))
            try #require(old.coreStateFormat == oldFormat, Comment(rawValue: name))
            let romID = SHA256.hash(data: try Data(contentsOf: fixture, options: .mappedIfSafe)).description
            #expect(old.romID == romID, Comment(rawValue: name))
            try await runtime.startInputRecordingInBackground(to: replay)
            runtime.advanceOneFrame(input: input)
            for _ in 0..<11 { runtime.advanceOneFrame() }
            try await runtime.stopInputRecordingInBackground()
            let expected = try #require(runtime.video.frame?.full?.dataProvider?.data) as Data
            #expect(try InputReplay.read(from: replay).coreID == oldDigest)
            try await runtime.closeInBackground()

            let unknownDigest = "SHA256 digest: " + String(repeating: "0", count: 64)
            let unreviewed = Snapshot(coreID: unknownDigest, romID: old.romID, date: old.date, bytes: old.bytes, preview: nil)
            try SnapshotStore.write(unreviewed, to: saves.appending(path: "Slot 3.state"))
            setPortableCoreDirectory(mergedCore.deletingLastPathComponent().path)
            try await runtime.openInBackground(game)
            runtime.togglePause()
            #expect(runtime.slots.map(\.id) == [1], Comment(rawValue: name))
            await #expect(throws: SnapshotStore.Failure.incompatible) { try await runtime.loadSnapshot(3) }
            try await runtime.loadSnapshot(1)
            runtime.advanceOneFrame(input: input)
            for _ in 0..<11 { runtime.advanceOneFrame() }
            let actual = try #require(runtime.video.frame?.full?.dataProvider?.data) as Data
            #expect(actual == expected, Comment(rawValue: name))
            try await runtime.saveSnapshot(2)
            let resumed = try JSONDecoder().decode(Snapshot.self,
                                                    from: Data(contentsOf: saves.appending(path: "Slot 2.state")))
            #expect(resumed.coreID == newDigest)
            #expect(resumed.coreStateFormat == .mgba)
            await #expect(throws: InputReplaySessionIssue.incompatibleRecording) {
                try await runtime.playInputReplayInBackground(from: replay)
            }
            #expect(runtime.inputReplayMode == .idle)
            try await runtime.closeInBackground()
        }
    }

    @Test(.enabled(if: ROMPlatform.coreArchitecture == "arm64" &&
                       ProcessInfo.processInfo.environment["HANDHELD_VERIFY_PORTABLE_STATES"] == "1")) @MainActor
    func portableSnapshotsRestoreAcrossResignedNativeCores() async throws {
        let environment = ProcessInfo.processInfo.environment["HANDHELD_CORES"]
        defer { setPortableCoreDirectory(environment) }
        let root = FileManager.default.temporaryDirectory.appending(path: "handheld-portable-states-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let worktree = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let dsCore = try StudioPaths().dsCore(resolution: .native)
        let dsVariant = String(dsCore.lastPathComponent.dropLast("_libretro.dylib".count))
        let threeDSCore = try #require(StudioPaths().enhancedCore(for: .threeDS))
        let threeDSVariant = String(threeDSCore.lastPathComponent.dropLast("_libretro.dylib".count))
        let fixtures: [(core: String, rom: String, format: CoreStateFormat, supportsReplay: Bool)] = [
            ("mgba_cheats", ".build/fixtures/varooom-3d.gba", .mgba, true),
            (dsVariant, ".build/fixtures/quina.nds", .melonDS, true),
            (threeDSVariant, ".build/fixtures/2048-3ds.3dsx", .azahar, false),
        ]

        for (core, rom, format, supportsReplay) in fixtures {
            setPortableCoreDirectory(environment)
            let name = "\(core)_libretro.dylib"
            let original = try StudioPaths().core(name)
            let first = try portableCoreCopy(original, core: core, in: root.appending(path: "\(core)-first"), suffix: "first",
                                             worktree: worktree)
            let second = try portableCoreCopy(original, core: core, in: root.appending(path: "\(core)-second"), suffix: "second",
                                              worktree: worktree)
            #expect(first.digest != second.digest)

            let paths = StudioPaths(data: root.appending(path: "\(core)-profile"))
            let library = Library(paths: paths)
            let game = try #require(try library.insert([worktree.appending(path: rom)]))
            let stateFolder = paths.gameDirectory(game)
            let snapshotURL = stateFolder.appending(path: "Slot 1.state")
            let replayURL = root.appending(path: "\(core).hhinput")
            let runtime = Runtime(paths: paths)
            runtime.muted = true
            defer { runtime.terminate() }

            setPortableCoreDirectory(first.directory.path)
            try await runtime.openInBackground(game)
            try await waitForPortableCoreFrames(runtime)
            runtime.togglePause()
            try await runtime.saveSnapshot(1)
            let originalSnapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: snapshotURL))
            #expect(originalSnapshot.coreID == first.digest, "\(core) must use the first re-signed artifact")
            #expect(originalSnapshot.coreStateFormat == format)
            #expect(originalSnapshot.preview != nil)

            #expect(runtime.supportsInputReplay == supportsReplay)
            if supportsReplay {
                try await runtime.startInputRecordingInBackground(to: replayURL)
                runtime.advanceOneFrame()
                try await runtime.stopInputRecordingInBackground()
                #expect(try InputReplay.read(from: replayURL).coreID == first.digest)
            }
            try await runtime.closeInBackground()

            setPortableCoreDirectory(second.directory.path)
            try await runtime.openInBackground(game)
            runtime.togglePause()
            #expect(runtime.slots.map(\.id) == [1], "\(core) must list the portable snapshot after a digest change")
            try await runtime.loadSnapshot(1)
            try await runtime.saveSnapshot(2)
            let recovered = try JSONDecoder().decode(Snapshot.self,
                                                     from: Data(contentsOf: stateFolder.appending(path: "Slot 2.state")))
            #expect(recovered.coreID == second.digest, "\(core) must reserialize using the second re-signed artifact")
            #expect(recovered.coreStateFormat == format)
            if supportsReplay {
                await #expect(throws: InputReplaySessionIssue.incompatibleRecording) {
                    try await runtime.playInputReplayInBackground(from: replayURL)
                }
                #expect(runtime.inputReplayMode == .idle)
            }
            try await runtime.closeInBackground()
        }
    }

    private func portableCoreCopy(_ original: URL, core: String, in resources: URL, suffix: String, worktree: URL)
        throws -> (directory: URL, digest: String) {
        let source = try original.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        try #require(source.isRegularFile == true && source.isSymbolicLink != true,
                     "Use a regular core binary when creating a signing fixture.")
        let directory = resources.appending(path: "Cores/\(ROMPlatform.coreArchitecture)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let copy = directory.appending(path: original.lastPathComponent)
        try FileManager.default.copyItem(at: original, to: copy)

        let signing = Process()
        signing.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        signing.arguments = ["--force", "--sign", "-", "--identifier", "handheld.portable.\(core).\(suffix)", copy.path]
        signing.standardError = FileHandle.nullDevice
        try signing.run()
        signing.waitUntilExit()
        try #require(signing.terminationStatus == 0, "Could not re-sign \(copy.lastPathComponent)")

        let manifest = resources.appending(path: "CoreProvenance.json")
        let provision = Process()
        provision.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        provision.arguments = ["python3", worktree.appending(path: "Scripts/core-provenance.py").path,
                               "bundle-manifest", "--output-dir", original.deletingLastPathComponent().path,
                               "--bundle-dir", directory.path, "--manifest", manifest.path]
        try provision.run()
        provision.waitUntilExit()
        try #require(provision.terminationStatus == 0, "Could not create the build manifest for \(copy.lastPathComponent)")
        return (directory, SHA256.hash(data: try Data(contentsOf: copy, options: .mappedIfSafe)).description)
    }

    private func setPortableCoreDirectory(_ directory: String?) {
        if let directory { setenv("HANDHELD_CORES", directory, 1) }
        else { unsetenv("HANDHELD_CORES") }
    }

    @MainActor
    private func waitForPortableCoreFrames(_ runtime: Runtime) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while (runtime.video.frame == nil || runtime.completedCoreFrames < 4) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(runtime.video.frame != nil && runtime.completedCoreFrames >= 4)
    }
}
