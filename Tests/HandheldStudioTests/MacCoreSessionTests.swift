import CryptoKit
import Darwin
import Foundation
import RetroBridge
import Testing
@testable import HandheldStudio
@testable import StudioCoreSupport

@Suite
struct MacCoreSessionTests {
    @Test @MainActor
    func keepsCoreCallsOnOneBackgroundThreadAndOwnsCopiedMedia() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "handheld-mac-core-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let core = try StudioPaths(data: root).core("mgba_libretro.dylib")
        let rom = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/varooom-3d.gba")
        let opens = ThreadObservations()
        let load: @Sendable (inout [CChar]) -> OpaquePointer? = { error in
            opens.append(Self.threadID())
            return rb_create(core.path, rom.path, root.path, root.path, &error, error.count)
        }

        let main = Self.threadID()
        let session = try MacCoreSession.open(load)
        defer { session.close() }
        let outcome: (UInt64, Bool, MacCoreSession.Frame?, [Int16]) = await withCheckedContinuation { continuation in
            session.perform { raw in
                let succeeded = (0..<60).allSatisfy { _ in rb_run(raw) }
                continuation.resume(returning: (Self.threadID(), succeeded,
                                                MacCoreSession.copyFrame(from: raw), MacCoreSession.copyAudio(from: raw)))
            }
        }
        let (runThread, succeeded, originalFrame, audio) = outcome
        #expect(succeeded)
        #expect(runThread != main)
        #expect(opens.all == [runThread])
        let frame = try #require(originalFrame)
        #expect(frame.image.width == 240 && frame.image.height == 160)
        #expect(frame.pixels.count == frame.image.bytesPerRow * frame.image.height)
        #expect(!audio.isEmpty)
        let digest = SHA256.hash(data: frame.pixels)

        let (saveThread, state) = session.access { raw in
            (Self.threadID(), try? CoreSessionData.readState(from: raw))
        }
        #expect(saveThread == runThread)
        let saved = try #require(state)
        let resets = ThreadObservations()
        session.perform { raw in
            rb_reset(raw)
            if rb_run(raw), CoreSessionData.restoreState(saved, to: raw) { resets.append(Self.threadID()) }
        }
        session.close()
        #expect(resets.all == [runThread])
        #expect(SHA256.hash(data: frame.pixels) == digest)

        let reopened = try MacCoreSession.open(load)
        defer { reopened.close() }
        #expect(opens.all == [runThread, runThread])
        let resumed = reopened.access { rb_run($0) }
        #expect(resumed)
    }

    @Test @MainActor
    func softwareWorkerReleasesTheNativeCoreWhenBatteryPreparationFails() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "handheld-shared-core-prepare-\(UUID())")
        let saves = root.appending(path: "Saves")
        try files.createDirectory(at: saves, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let core = try StudioPaths(data: root).core("mgba_libretro.dylib")
        let rom = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures/varooom-3d.gba")
        let clock = saves.appending(path: "GBA Clock")
        let invalidClock = Data([0x58])
        try invalidClock.write(to: clock)
        let worker = SoftwareEmulationWorker(audio: AudioOutput(collectsPerformance: false))
        let id = UUID()
        let configuration = SoftwareEmulationWorker.Configuration(id: id, platform: .gba, core: core, rom: rom,
            saveFolder: saves, contentID: "prepare-failure", coreBuildID: "prepare-failure")

        do {
            _ = try await worker.open(configuration)
            _ = await worker.close(id)
            Issue.record("An invalid GBA clock did not reject session preparation")
            return
        } catch SoftwareEmulationError.invalidGBAClock {}
        #expect(try Data(contentsOf: clock) == invalidClock)

        let mac = try MacCoreSession.open { error in
            rb_create(core.path, rom.path, root.path, root.path, &error, error.count)
        }
        let ran = mac.access { rb_run($0) }
        mac.close()
        #expect(ran)

        try files.removeItem(at: clock)
        let reopened = try await worker.open(configuration)
        #expect(reopened.sampleRate > 0)
        #expect(await worker.close(id) == nil)
    }

    @Test(arguments: [Data(), Data([0x58])]) @MainActor
    func softwareWorkerRejectsIncompatibleCartridgeSavesWithoutChangingThem(_ bytes: Data) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "handheld-cartridge-restore-\(UUID())")
        let saves = root.appending(path: "Saves")
        try files.createDirectory(at: saves, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let core = try StudioPaths(data: root).core("mgba_libretro.dylib")
        let rom = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures/conways-conquerors.gbc")
        let save = saves.appending(path: "Game.sav")
        try bytes.write(to: save)
        let worker = SoftwareEmulationWorker(audio: AudioOutput(collectsPerformance: false))
        let id = UUID()
        let configuration = SoftwareEmulationWorker.Configuration(id: id, platform: .gbc, core: core, rom: rom,
            saveFolder: saves, contentID: "restore-check", coreBuildID: "restore-check")

        do {
            _ = try await worker.open(configuration)
            _ = await worker.close(id)
            Issue.record("Session opened with an invalid cartridge save")
        } catch SoftwareEmulationError.invalidBatterySize {
            #expect(bytes.isEmpty)
        } catch SoftwareEmulationError.incompatibleBattery(let filename) {
            #expect(!bytes.isEmpty && filename == "Game.sav")
        }
        #expect(try Data(contentsOf: save) == bytes)
    }

    @Test @MainActor
    func softwareWorkerSharesTheMacCoreThreadAndReleasesAnAbandonedSession() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "handheld-shared-thread-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = StudioPaths(data: root)
        let core = try paths.core("mgba_libretro.dylib")
        let rom = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/varooom-3d.gba")
        let load: @Sendable (inout [CChar]) -> OpaquePointer? = { error in
            rb_create(core.path, rom.path, root.path, root.path, &error, error.count)
        }
        let mac = try MacCoreSession.open(load)
        let threadID = mac.access { _ in Self.threadID() }
        mac.close()

        let observed = ThreadObservations()
        let (issues, cleanup) = try await playWithSoftwareWorker(core: core, rom: rom, root: root, observed: observed)
        #expect(Set(observed.all) == [threadID])
        var finished = false
        let watchTeardown = Task { @MainActor in
            for await _ in issues {}
            finished = !Task.isCancelled
        }
        defer { watchTeardown.cancel() }
        do {
            try await waitForMacCoreTestCondition("The abandoned worker did not finish releasing its native core") {
                finished
            }
        } catch {
            await cleanup()
            throw error
        }
        let reopened = try MacCoreSession.open(load)
        defer { reopened.close() }
        #expect(reopened.access { rb_run($0) })
    }

    @MainActor
    private func playWithSoftwareWorker(core: URL, rom: URL, root: URL, observed: ThreadObservations) async throws
        -> (AsyncStream<SoftwareEmulationWorker.Issue>, @MainActor () async -> Void) {
        let worker = SoftwareEmulationWorker(audio: AudioOutput(collectsPerformance: false)) {
            observed.append(Self.threadID())
        }
        let id = UUID()
        _ = try await worker.open(.init(id: id, platform: .gba, core: core, rom: rom,
                                        saveFolder: root.appending(path: "iPad"),
                                        contentID: "shared-thread-test", coreBuildID: "shared-thread-test"))
        do {
            let generation = worker.resume(id)
            try #require(generation != nil)
            try await waitForMacCoreTestCondition("The software worker did not run on the emulation thread") {
                observed.all.count >= 3
            }
            worker.pause(id)
            await worker.checkpoint(id)
        } catch {
            _ = await worker.close(id)
            throw error
        }
        return (worker.issues, { [weak worker] in _ = await worker?.close(id) })
    }

    private static func threadID() -> UInt64 {
        var id: UInt64 = 0
        pthread_threadid_np(nil, &id)
        return id
    }
}

private final class ThreadObservations: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UInt64] = []

    var all: [UInt64] { lock.withLock { values } }

    func append(_ thread: UInt64) { lock.withLock { values.append(thread) } }
}
