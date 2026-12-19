import Combine
import CoreGraphics
import Foundation
import ModernPlatforms
import StudioCoreSupport
import Testing
@testable import HandheldStudio

extension RuntimeTests {
    @Test @MainActor
    func macAsyncCloseResumesTheSameGameWhenBatteryWriteFails() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "handheld-mac-close-write-failure-\(UUID())")
        defer { try? files.removeItem(at: root) }
        let paths = StudioPaths(data: root)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([macLaunchFixture("conways-conquerors.gbc")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        try await runtime.openInBackground(game)
        let session = try #require(runtime.snapshotSessionIdentity)
        let battery = paths.classicBatteryURL(game)
        try files.createDirectory(at: battery, withIntermediateDirectories: false)
        defer {
            if (try? battery.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                try? files.removeItem(at: battery)
            }
        }

        await #expect(throws: BatterySaveStore.WriteFailure.self) { try await runtime.closeInBackground() }
        #expect(!runtime.isGameTransitionInProgress && !runtime.paused)
        #expect(runtime.game?.id == game.id && runtime.snapshotSessionIdentity == session)
        #expect((try? SaveProfileAccess(battery.deletingLastPathComponent())) == nil)
        let framesAfterFailure = runtime.completedCoreFrames
        try await waitForMacCoreTestCondition("Playback did not resume after the battery write failed") {
            runtime.completedCoreFrames > framesAfterFailure
        }

        try files.removeItem(at: battery)
        try await runtime.closeInBackground()
        #expect(runtime.game == nil && runtime.snapshotSessionIdentity == nil)
        #expect(try Data(contentsOf: battery).count == 8192)
    }

    @Test @MainActor
    func macAsyncLaunchKeepsRunLoopResponsiveAndSwitchesNativeCores() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-mac-async-launch-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let gba = try #require(try library.insert([macLaunchFixture("varooom-3d.gba")]))
        let ds = try #require(try library.insert([macLaunchFixture("quina.nds")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        try await macLaunchBehindCoreGate(gba, competingWith: ds, in: runtime)
        try await waitForMacCoreTestCondition("The GBA core did not produce a playing frame", timeout: .seconds(6)) {
            runtime.video.frame?.width == 240 && runtime.video.frame?.height == 160 && runtime.completedCoreFrames >= 3
        }
        let gbaSession = try #require(runtime.snapshotSessionIdentity)
        try await runtime.saveSnapshot(1)

        let missing = Game(id: UUID(), url: folder.appending(path: "missing.gba"), platform: .gba)
        let beforeFailedPreflight = runtime.completedCoreFrames
        await #expect(throws: (any Error).self) { try await runtime.openInBackground(missing) }
        #expect(!runtime.isOpeningGame)
        #expect(runtime.game?.id == gba.id)
        #expect(runtime.snapshotSessionIdentity == gbaSession)
        try await waitForMacCoreTestCondition("The original GBA session stopped after rejecting a missing ROM") {
            runtime.completedCoreFrames > beforeFailedPreflight
        }

        try await macLaunchBehindCoreGate(ds, competingWith: gba, in: runtime)
        let dsSession = try #require(runtime.snapshotSessionIdentity)
        #expect(dsSession != gbaSession)
        try await waitForMacCoreTestCondition("The replacement DS core did not produce both screens", timeout: .seconds(8)) {
            guard let frame = runtime.video.frame else { return false }
            return frame.width == 256 && frame.height == 384 && frame.touch != nil && runtime.completedCoreFrames >= 3
        }
        try await runtime.openInBackground(gba)
        #expect(runtime.slots.map(\.id) == [1])
        #expect(runtime.slots.first?.preview != nil)
    }

    @Test @MainActor
    func macAsyncCloseKeepsRunLoopResponsiveAndFlushesCartridgeSaveBeforeReopening() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-mac-async-close-\(UUID())")
        defer { try? files.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([macLaunchFixture("conways-conquerors.gbc")]))
        let nextGame = try #require(try library.insert([macLaunchFixture("varooom-3d.gba")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        try await runtime.openInBackground(game)
        runtime.togglePause()
        try await waitForMacCoreTestCondition("The GBC did not pause before closing") {
            runtime.paused && !runtime.hasContinuousFrameInFlight
        }
        let oldSession = try #require(runtime.snapshotSessionIdentity)
        let battery = paths.classicBatteryURL(game)
        let saveDirectory = battery.deletingLastPathComponent()
        let exported = folder.appending(path: "Expected.sav")
        try await runtime.exportSave(to: exported)
        let expected = try Data(contentsOf: exported)
        try #require(expected.count == 8192)
        #expect(!files.fileExists(atPath: battery.path))

        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        let probe = MainRunLoopProbe()
        defer { probe.stop() }
        // This accepted step is queued behind the gate when close retires the session.
        try #require(runtime.requestFrameStep())
        #expect(runtime.frameStepInProgress)
        let closing = Task { @MainActor in try await runtime.closeInBackground() }
        var terminationStarted = false
        var terminationFinished = false
        var termination: Task<Void, any Error>?
        do {
            try await waitForMacCoreTestCondition("The close did not reserve the session") {
                runtime.isGameTransitionInProgress && gate.isHoldingWorker
            }
            termination = Task { @MainActor in
                terminationStarted = true
                try await runtime.finishForApplicationTermination()
                terminationFinished = true
            }
            try await waitForMacCoreTestCondition("The run loop stopped ticking while closing the cartridge") {
                gate.isHoldingWorker && runtime.isGameTransitionInProgress && terminationStarted && probe.ticks >= 4
            }
            #expect(!terminationFinished)
            #expect(runtime.snapshotSessionIdentity == oldSession && runtime.game?.id == game.id)
            #expect(!files.fileExists(atPath: battery.path))
            #expect((try? SaveProfileAccess(saveDirectory)) == nil)
            await #expect(throws: StudioError.self) { try await runtime.openInBackground(nextGame) }
            await #expect(throws: StudioError.self) { try await runtime.closeInBackground() }
            #expect(gate.isHoldingWorker && runtime.isGameTransitionInProgress)
        } catch {
            gate.release()
            _ = await closing.result
            _ = await termination?.result
            throw error
        }

        gate.release()
        try await closing.value
        let finish = try #require(termination)
        try await finish.value
        #expect(terminationFinished)
        #expect(!runtime.isGameTransitionInProgress)
        #expect(!runtime.frameStepInProgress)
        #expect(runtime.game == nil && runtime.snapshotSessionIdentity == nil)
        #expect(runtime.video.frame == nil && runtime.video.metalFrame == nil)
        #expect(try Data(contentsOf: battery) == expected)
        do {
            let access = try SaveProfileAccess(saveDirectory)
            withExtendedLifetime(access) {}
        }

        try await runtime.openInBackground(game)
        let newSession = try #require(runtime.snapshotSessionIdentity)
        #expect(newSession != oldSession)
        try await runtime.exportSave(to: exported)
        #expect(try Data(contentsOf: exported) == expected)
    }

    @Test @MainActor
    func macAsyncLaunchRecoversAfterTheCoreRejectsTheROM() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-mac-failed-launch-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let gba = try #require(try library.insert([macLaunchFixture("varooom-3d.gba")]))
        let malformedROM = folder.appending(path: "empty.gba")
        try Data().write(to: malformedROM)
        let invalid = Game(id: UUID(), url: malformedROM, platform: .gba)
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        await #expect(throws: (any Error).self) { try await runtime.openInBackground(invalid) }
        #expect(!runtime.isOpeningGame)
        #expect(runtime.game == nil)
        #expect(runtime.snapshotSessionIdentity == nil)
        #expect(runtime.video.frame == nil)

        try await runtime.openInBackground(gba)
        #expect(!runtime.isOpeningGame)
        #expect(runtime.game?.id == gba.id)
        try await waitForMacCoreTestCondition("A valid GBA did not boot after a rejected ROM", timeout: .seconds(6)) {
            runtime.video.frame?.width == 240 && runtime.completedCoreFrames >= 3
        }
    }

    @Test @MainActor
    func macAsyncLaunchCancellationClosesTheUnpublishedCoreAndReleasesItsSave() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-mac-cancelled-launch-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let gba = try #require(try library.insert([macLaunchFixture("varooom-3d.gba")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        let saves = paths.gameDirectory(gba)
        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        let launch = Task { @MainActor in try await runtime.openInBackground(gba) }
        do {
            try await waitForMacCoreTestCondition("The unpublished launch did not acquire its save lock") {
                gate.isHoldingWorker && runtime.isOpeningGame &&
                    FileManager.default.fileExists(atPath: saves.appending(path: ".link.lock").path) &&
                    (try? SaveProfileAccess(saves)) == nil
            }
        } catch {
            gate.release()
            _ = await launch.result
            throw error
        }
        launch.cancel()
        gate.release()
        await #expect(throws: CancellationError.self) { try await launch.value }
        #expect(!runtime.isOpeningGame)
        #expect(runtime.game == nil)
        #expect(runtime.video.frame == nil)

        try await runtime.openInBackground(gba)
        #expect(runtime.game?.id == gba.id)
        #expect(runtime.video.frame?.width == 240)
    }

    @Test @MainActor
    func macAsyncLaunchPublishesTheFirst3DSFrameWithItsSession() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-mac-3ds-launch-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let imported = try #require(try library.insert([macLaunchFixture("2048-3ds.3dsx")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        let resolutions: [AzaharVulkanResolution] = paths.threeDSVulkanRenderer() == nil ? [.native] : [.native, .double]
        for resolution in resolutions {
            try library.setThreeDSResolution(resolution, for: imported)
            let game = try #require(library.games.first { $0.id == imported.id })
            var firstFrame: (size: CGSize, gameID: UUID?, sessionID: UUID?, sequence: UInt64?)?
            let rasterSizes = runtime.video.$frame.compactMap { frame in
                frame.map { CGSize(width: $0.width, height: $0.height) }
            }
            let metalSizes = runtime.video.$metalFrame.compactMap { frame in
                frame.map { CGSize(width: $0.width, height: $0.height) }
            }
            let observation = rasterSizes.merge(with: metalSizes).sink { [weak runtime] size in
                guard firstFrame == nil, let runtime else { return }
                firstFrame = (size, runtime.game?.id, runtime.snapshotSessionIdentity, runtime.videoSequence)
            }
            defer { observation.cancel() }

            try await runtime.openInBackground(game)
            try await waitForMacCoreTestCondition("3DS at \(resolution.title) did not present an opening frame", timeout: .seconds(8)) {
                firstFrame != nil
            }
            let first = try #require(firstFrame)
            let sessionID = try #require(runtime.snapshotSessionIdentity)
            #expect(first.gameID == game.id)
            #expect(first.sessionID == sessionID)
            #expect(first.size == CGSize(width: 400 * resolution.rawValue, height: 480 * resolution.rawValue))
            #expect(runtime.threeDSResolution == resolution)
            #expect(!runtime.isOpeningGame)
            let firstSequence = try #require(first.sequence)
            try await waitForMacCoreTestCondition("3DS at \(resolution.title) did not continue presenting", timeout: .seconds(8)) {
                runtime.completedCoreFrames >= 3 && (runtime.videoSequence ?? 0) > firstSequence
            }
            try await runtime.closeInBackground()
        }
    }

    @MainActor
    private func macLaunchBehindCoreGate(_ game: Game, competingWith other: Game, in runtime: Runtime) async throws {
        let previousGameID = runtime.game?.id
        let previousSessionID = runtime.snapshotSessionIdentity
        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        let probe = MainRunLoopProbe()
        defer { probe.stop() }
        let launch = Task { @MainActor in try await runtime.openInBackground(game) }
        do {
            try await waitForMacCoreTestCondition("The launch did not suspend while the native core queue was held") {
                runtime.isOpeningGame && gate.isHoldingWorker
            }
            let startingTicks = probe.ticks
            try await waitForMacCoreTestCondition("The main run loop stopped ticking while opening a game") {
                runtime.isOpeningGame && gate.isHoldingWorker && probe.ticks >= startingTicks + 4
            }
            #expect(runtime.game?.id == previousGameID || runtime.game == nil)
            if runtime.game != nil { #expect(runtime.snapshotSessionIdentity == previousSessionID) }

            await #expect(throws: (any Error).self) { try await runtime.openInBackground(other) }
            #expect(gate.isHoldingWorker && runtime.isOpeningGame)
        } catch {
            gate.release()
            _ = await launch.result
            throw error
        }
        gate.release()
        try await launch.value
        #expect(!runtime.isOpeningGame)
        #expect(runtime.game?.id == game.id)
    }

    private func macLaunchFixture(_ name: String) -> URL {
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: ".build/fixtures/\(name)")
    }
}
