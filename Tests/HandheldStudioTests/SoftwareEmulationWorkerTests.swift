import CoreGraphics
import CryptoKit
import Darwin
import Dispatch
import Foundation
import ImageIO
import Testing
@testable import HandheldStudio
@testable import StudioCoreSupport

@Suite
struct SoftwareEmulationWorkerTests {
    @Test @MainActor
    func softwareWorkerKeepsProgressWhenBatteryWritePreventsClosing() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "handheld-worker-battery-\(UUID())")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let rom = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures/conways-conquerors.gbc")
        let core = try StudioPaths(data: root).core("mgba_libretro.dylib")
        let worker = SoftwareEmulationWorker(audio: AudioOutput(collectsPerformance: false))
        let id = UUID()
        let game = SoftwareEmulationWorker.Configuration(id: id, platform: .gbc, core: core, rom: rom,
            saveFolder: root, contentID: "software-battery-test", coreBuildID: "software-battery-test")
        let destination = root.appending(path: "Game.sav")
        var observed: SoftwareEmulationWorker.Issue?
        let issues = worker.issues
        let listener = Task {
            for await issue in issues where issue.sessionID == id {
                observed = issue
                return
            }
        }
        defer { listener.cancel() }
        let observedFrames = ObservedSoftwareFrames()
        let frames = worker.frames
        let delivery = Task.detached {
            for await frame in frames where frame.sessionID == id { await observedFrames.record(frame) }
        }
        defer { delivery.cancel() }

        _ = try await worker.open(game)
        do {
            // Open before blocking the file so restore succeeds and only the write fails.
            try files.createDirectory(at: destination, withIntermediateDirectories: false)
            await worker.checkpoint(id)
            try await waitForMacCoreTestCondition("The worker did not report the failed cartridge save") { observed != nil }
            let event = try #require(observed)
            guard case .battery(let failure) = event.detail, case .battery(let legacyDetail) = event.reason else {
                Issue.record("Expected a battery failure in both worker issue formats.")
                _ = await worker.close(id)
                return
            }
            #expect(failure.destination.path == destination.path)
            #expect((failure.cause as NSError).domain == NSCocoaErrorDomain)
            #expect(legacyDetail == failure.cause.localizedDescription)

            let originalGeneration = try #require(worker.resume(id))
            let beforeClose = try await playbackFrame(in: observedFrames, generation: originalGeneration)
            let gate = MacCoreWorkerGate()
            try await gate.waitUntilHeld()
            do {
                defer { gate.release() }
                let closing = Task { await worker.closeWithBatteryFailure(id) }
                await Task.yield()
                try await waitForMacCoreTestCondition("Closing did not fence playback before the core was available") {
                    worker.resume(id) == nil
                }
                gate.release()
                let blocked = try #require(await closing.value)
                #expect(blocked.destination == failure.destination)
                #expect((blocked.cause as NSError).code == (failure.cause as NSError).code)
                #expect(blocked.cause.localizedDescription == legacyDetail)
            }

            try await worker.saveState(id)
            #expect(await worker.close(id) == legacyDetail)
            let newGeneration = try #require(worker.resume(id, unlessFaulted: true))
            #expect(newGeneration != originalGeneration)
            let afterClose = try await playbackFrame(in: observedFrames, generation: newGeneration)
            #expect(afterClose.sequence > beforeClose.sequence)

            try files.removeItem(at: destination)
            #expect(await worker.closeWithBatteryFailure(id) == nil)
            #expect(try Data(contentsOf: destination).count == 8192)
            await #expect(throws: SoftwareEmulationError.self) { try await worker.saveState(id) }
            let reopened = try await worker.open(game)
            #expect(reopened.hasSaveState)
        } catch {
            if (try? destination.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                try? files.removeItem(at: destination)
            }
            _ = await worker.close(id)
            throw error
        }
        #expect(await worker.close(id) == nil)
    }

    @Test(.enabled(if: (try? StudioPaths().core("mgba_cheats_libretro.dylib")) != nil))
    @MainActor
    func softwareWorkerRejectsEmbeddedNULCheatsAndPreservesStoredList() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "handheld-worker-cheats-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/dmg-acid2.gb")
        let core = try StudioPaths(data: root).core("mgba_cheats_libretro.dylib")
        let worker = SoftwareEmulationWorker(audio: AudioOutput(collectsPerformance: false))
        let id = UUID()
        let malformed = "016D01C1\u{0}ignored"
        let legacy = EmulationCheat(title: "Legacy disabled cheat", code: malformed, enabled: false)
        let file = root.appending(path: "Cheats.json")
        try JSONEncoder().encode([legacy]).write(to: file, options: .atomic)

        let opened = try await worker.open(.init(id: id, platform: .gb, core: core, rom: fixture, saveFolder: root,
                                                 contentID: "software-cheat-test", coreBuildID: "software-cheat-test"))
        do {
            try #require(opened.supportsCheats)
            #expect(opened.cheats.map(\.id) == [legacy.id])
            let accepted = try await worker.addCheat(id, title: " GameShark ", code: " \n01A500C1\t ")
            #expect(accepted.last?.code == "01A500C1")
            #expect(accepted.last?.title == "GameShark")
            let before = try Data(contentsOf: file)

            do {
                _ = try await worker.addCheat(id, title: "Truncated code", code: malformed)
                Issue.record("A cheat containing an embedded NUL was accepted.")
            } catch SoftwareEmulationError.invalidCheat {
                #expect(try Data(contentsOf: file) == before)
            }

            do {
                _ = try await worker.setCheat(id, cheat: legacy.id, enabled: true)
                Issue.record("A saved cheat containing an embedded NUL was activated.")
            } catch SoftwareEmulationError.cheatApplicationFailed {
                #expect(try Data(contentsOf: file) == before)
            }
            let saved = try EmulationCheatList.read(EmulationCheat.self, from: file)
            #expect(saved.map(\.enabled) == [false, true])
            #expect(saved.first?.code == malformed)
        } catch {
            _ = await worker.close(id)
            throw error
        }
        #expect(await worker.close(id) == nil)
    }

    @Test
    func softwareFrameLeasesSurviveBackpressureAndCoreClose() throws {
        let rom = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/varooom-3d.gba")
        let root = FileManager.default.temporaryDirectory.appending(path: "handheld-software-video-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let core = try StudioPaths(data: root).core("mgba_libretro.dylib")

        let (retained, digests): ([SoftwareDisplayRaster], [SHA256.Digest]) = try EmulationThread.shared.sync {
            Result { try Self.saturateSoftwareFrames(core: core, rom: rom, root: root) }
        }.get()
        #expect(retained.map { SHA256.hash(data: $0.pixels) } == digests)
        #expect(retained.allSatisfy { $0.image?.width == 240 })
    }

    private static func saturateSoftwareFrames(core: URL, rom: URL, root: URL) throws -> ([SoftwareDisplayRaster], [SHA256.Digest]) {
        let session = try SoftwareEmulationSession(.init(id: UUID(), platform: .gba, core: core, rom: rom,
            saveFolder: root, contentID: "software-video-test", coreBuildID: "software-video-test"))
        defer { session.close() }
        var retained: [SoftwareDisplayRaster] = []
        for _ in 0..<4 {
            try session.run(input: .init())
            let frame = try #require(session.frame())
            retained.append(try #require(frame.raster))
        }
        let digests = retained.map { SHA256.hash(data: $0.pixels) }
        for _ in 0..<8 {
            try session.run(input: .init(buttons: RetroButton.a.mask))
            #expect(session.frame() == nil)
            #expect(retained.map { SHA256.hash(data: $0.pixels) } == digests)
        }

        let cpuCopy = try #require(retained.last?.copyForCPU())
        #expect(SHA256.hash(data: cpuCopy.pixels) == digests.last)
        retained.removeLast()
        // A core may now send only duplicate callbacks. Deliver the latest scratch frame without another run.
        let restoredDelivery = try #require(session.frame()?.raster)
        #expect(restoredDelivery.width == 240)
        #expect(restoredDelivery.height == 160)
        #expect(restoredDelivery.stride >= 240 * 4)
        #expect(SHA256.hash(data: cpuCopy.pixels) == digests.last)
        let firstDigests = Array(digests.dropLast())
        #expect(retained.map { SHA256.hash(data: $0.pixels) } == firstDigests)
        retained.append(restoredDelivery)
        return (retained, firstDigests + [SHA256.hash(data: restoredDelivery.pixels)])
    }

    @Test @MainActor
    func softwareWorkerKeepsEmulatingWhileTheMainThreadIsBusy() async throws {
        let rom = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/varooom-3d.gba")
        let root = FileManager.default.temporaryDirectory.appending(path: "handheld-worker-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let core = try StudioPaths(data: root).core("mgba_libretro.dylib")
        let worker = SoftwareEmulationWorker(audio: AudioOutput(collectsPerformance: false))
        let id = UUID()
        let game = SoftwareEmulationWorker.Configuration(
            id: id, platform: .gba, core: core, rom: rom, saveFolder: root,
            contentID: "software-worker-regression", coreBuildID: "software-worker-regression"
        )
        _ = try await worker.open(game)
        let latest = LatestSequence()
        let frames = worker.frames
        let delivery = Task.detached {
            for await frame in frames where frame.sessionID == id {
                await latest.record(frame.sequence)
            }
        }
        defer { delivery.cancel() }
        worker.resume(id)

        do {
            let before = try await firstSequence(latest)
            usleep(250_000)
            let after = try #require(await latest.value)
            #expect(after >= before + 3)

            worker.pause(id)
            await worker.checkpoint(id)
            try await worker.saveState(id)
            try await worker.loadState(id)
        } catch {
            _ = await worker.close(id)
            throw error
        }
        #expect(await worker.close(id) == nil)
    }

    @Test @MainActor
    func softwareWorkerPauseRetiresOldMediaAndAllowsPausedStatePreview() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "handheld-worker-pause-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let core = try StudioPaths(data: root).core("mgba_libretro.dylib")
        let rom = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/varooom-3d.gba")
        let audio = AudioOutput(collectsPerformance: true)
        let gate = SoftwareFrameGate()
        let worker = SoftwareEmulationWorker(audio: audio) { gate.didRunFrame() }
        let id = UUID()
        _ = try await worker.open(.init(id: id, platform: .gba, core: core, rom: rom, saveFolder: root,
                                        contentID: "software-pause-regression", coreBuildID: "software-pause-regression"))

        let observed = ObservedSoftwareFrames()
        let frames = worker.frames
        let delivery = Task.detached {
            for await frame in frames where frame.sessionID == id {
                await observed.record(frame)
            }
        }
        defer { delivery.cancel() }

        do {
            let initial = try #require(worker.resume(id))
            try await waitForMacCoreTestCondition("The first guest frame did not reach the gate") { gate.isHolding(1) }

            worker.pause(id)
            let probe = MainRunLoopProbe()
            defer { probe.stop() }
            try await waitForMacCoreTestCondition("Pausing stalled the UI while a frame was retiring") {
                gate.isHolding(1) && probe.ticks >= 4
            }
            let resumed = try #require(worker.resume(id))
            #expect(resumed != initial)
            #expect(gate.isHolding(1))
            gate.release(1)

            try await waitForMacCoreTestCondition("Playback did not resume after retiring the old frame") { gate.isHolding(2) }
            #expect(audio.performanceCounters?.enqueuedFrames == 0)
            #expect(await observed.generations.isEmpty)
            gate.release(2)

            let deadline = ContinuousClock.now + .seconds(5)
            while !(await observed.generations.contains(resumed)) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(await observed.generations.contains(resumed))
            #expect(!(await observed.generations.contains(initial)))

            worker.pause(id)
            try await worker.saveState(id)
            let saveURL = root.appending(path: "Quick Save.plist")
            let saved = try Data(contentsOf: saveURL)
            let savedRecord = try PropertyListDecoder().decode(QuickSaveRecord.self, from: saved)
            let savedPixels = try previewPixels(from: savedRecord)
            let savedCycles = try gbaMasterCycles(in: savedRecord.data)

            worker.setInput(.init(buttons: RetroButton.start.mask | RetroButton.a.mask))
            let advanced = try #require(worker.resume(id))
            try await waitForDifferentPlaybackFrame(in: observed, generation: advanced, than: savedPixels)
            worker.pause(id)
            try await worker.saveState(id)
            let laterRecord = try readQuickSave(from: saveURL)
            let laterPixels = try previewPixels(from: laterRecord)
            let laterCycles = try gbaMasterCycles(in: laterRecord.data)
            try #require(laterPixels != savedPixels, "The guest was paused on two different pictures")
            try #require(laterCycles != savedCycles)

            try saved.write(to: saveURL, options: .atomic)
            let pausedRuns = gate.completedRuns
            let loaded = try await worker.loadState(id)
            let returnedPreview = try #require(loaded.preview)
            #expect(returnedPreview.raster == nil)
            #expect(try pixels(of: #require(returnedPreview.image)) == savedPixels)
            let previewDeadline = ContinuousClock.now + .seconds(5)
            while await observed.preview == nil && ContinuousClock.now < previewDeadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            let restored = try #require(await observed.preview)
            let restoredPixels = try pixels(of: #require(restored.image))
            #expect(restoredPixels == savedPixels)
            #expect(restoredPixels != laterPixels)
            #expect(gate.completedRuns == pausedRuns)

            try await worker.saveState(id)
            let resaved = try readQuickSave(from: saveURL)
            #expect(try previewPixels(from: resaved) == savedPixels)
            #expect(try gbaMasterCycles(in: resaved.data) == savedCycles)

            var legacy = laterRecord
            legacy.preview = nil
            var damagedPreview = savedRecord
            damagedPreview.preview = Data([0x00, 0x01, 0x02])
            let previewCount = await observed.previewCount
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            var lastRevision = loaded.stateRevision
            for (stateWithoutPreview, expectedCycles) in [(legacy, laterCycles), (damagedPreview, savedCycles)] {
                try encoder.encode(stateWithoutPreview).write(to: saveURL, options: .atomic)
                let loaded = try await worker.loadState(id)
                #expect(loaded.preview == nil)
                #expect(loaded.stateRevision != lastRevision)
                lastRevision = loaded.stateRevision
                try await worker.saveState(id)
                let resaved = try readQuickSave(from: saveURL)
                #expect(resaved.preview == nil)
                #expect(try gbaMasterCycles(in: resaved.data) == expectedCycles)
            }
            try await Task.sleep(for: .milliseconds(100))
            #expect(await observed.previewCount == previewCount, "A save without a usable preview must not publish stale pixels")
            #expect(gate.completedRuns == pausedRuns)
        } catch {
            gate.release(1)
            gate.release(2)
            _ = await worker.close(id)
            throw error
        }
        #expect(await worker.close(id) == nil)
    }

    private func firstSequence(_ latest: LatestSequence) async throws -> UInt64 {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if let sequence = await latest.value { return sequence }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(await latest.value, "The software worker did not publish a frame.")
    }

    private func waitForDifferentPlaybackFrame(in observed: ObservedSoftwareFrames, generation: UUID,
                                               than savedPixels: Data) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        var testedSequence: UInt64?
        var changedFrames = 0
        while changedFrames < 3 && ContinuousClock.now < deadline {
            if let frame = await observed.playback, frame.playbackGeneration == generation, frame.sequence != testedSequence {
                changedFrames = try pixels(of: #require(frame.image)) != savedPixels ? changedFrames + 1 : 0
                testedSequence = frame.sequence
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(changedFrames >= 3, "The resumed guest never drew a different picture")
    }

    private struct QuickSaveRecord: Codable {
        let configurationID: String
        let data: Data
        var preview: Data?
    }

    private func playbackFrame(in observed: ObservedSoftwareFrames, generation: UUID) async throws -> SoftwareEmulationWorker.Frame {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if let frame = await observed.playback, frame.playbackGeneration == generation { return frame }
            try await Task.sleep(for: .milliseconds(5))
        }
        let frame = await observed.playback
        try #require(frame?.playbackGeneration == generation, "The worker did not publish frames for the requested playback")
        return try #require(frame)
    }

    private func readQuickSave(from url: URL) throws -> QuickSaveRecord {
        try PropertyListDecoder().decode(QuickSaveRecord.self, from: Data(contentsOf: url))
    }

    private func previewPixels(from save: QuickSaveRecord) throws -> Data {
        let encoded = try #require(save.preview)
        let source = try #require(CGImageSourceCreateWithData(encoded as CFData, nil))
        return try pixels(of: #require(CGImageSourceCreateImageAtIndex(source, 0, nil)))
    }

    private func pixels(of image: CGImage) throws -> Data {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try #require(context.data), count: context.bytesPerRow * context.height)
    }

    private func gbaMasterCycles(in state: Data) throws -> UInt32 {
        // The three UInt32 identity fields in mGBA's raw GBA state precede masterCycles.
        let offset = 3 * MemoryLayout<UInt32>.size
        try #require(state.count >= offset + MemoryLayout<UInt32>.size)
        return state.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }
}

private actor LatestSequence {
    private(set) var value: UInt64?

    func record(_ sequence: UInt64) { value = sequence }
}

private actor ObservedSoftwareFrames {
    private(set) var generations: [UUID?] = []
    private(set) var playback: SoftwareEmulationWorker.Frame?
    private(set) var preview: SoftwareEmulationWorker.Frame?
    private(set) var previewCount = 0

    func record(_ frame: SoftwareEmulationWorker.Frame) {
        generations.append(frame.playbackGeneration)
        if frame.playbackGeneration == nil {
            preview = frame
            previewCount += 1
        } else {
            playback = frame
        }
    }
}

private final class SoftwareFrameGate: @unchecked Sendable {
    private let lock = NSLock()
    private let gates = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
    private var runs = 0
    private var holding: Int?

    var completedRuns: Int { lock.withLock { runs } }

    func didRunFrame() {
        let count = lock.withLock {
            runs += 1
            if runs <= gates.count { holding = runs }
            return runs
        }
        guard count <= gates.count else { return }
        _ = gates[count - 1].wait(timeout: .now() + .seconds(3))
        lock.withLock { holding = nil }
    }

    func isHolding(_ count: Int) -> Bool { lock.withLock { holding == count } }

    func release(_ count: Int) { gates[count - 1].signal() }
}
