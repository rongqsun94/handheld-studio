import CoreGraphics
import Foundation
import StudioCoreSupport
import Testing
@testable import HandheldStudio

extension RuntimeTests {
    @Test @MainActor
    func macAsyncSnapshotSavesTheAcceptedPausedFrame() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "handheld-paused-step-snapshot-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = StudioPaths(data: root)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([macSnapshotFixture("varooom-3d.gba")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        runtime.togglePause()
        try await waitForMacSnapshotCondition("The continuous frame did not drain") { !runtime.hasContinuousFrameInFlight }
        let original = try #require(runtime.video.frame?.full)
        let completed = runtime.completedCoreFrames

        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        try #require(runtime.requestFrameStep())
        let save = Task { @MainActor in try await runtime.saveSnapshot(1) }
        do {
            try await waitForMacSnapshotCondition("The snapshot did not queue behind the accepted step") {
                runtime.frameStepInProgress && runtime.isSnapshotOperationInProgress && gate.isHoldingWorker
            }
        } catch {
            gate.release()
            _ = await save.result
            throw error
        }
        // Cancellation after admission must still publish the save completed by the worker.
        save.cancel()
        gate.release()
        try await save.value

        let stepped = try #require(runtime.video.frame?.full)
        #expect(runtime.paused)
        #expect(!runtime.isSnapshotOperationInProgress)
        #expect(runtime.slots.map(\.id) == [1])
        #expect(runtime.completedCoreFrames == completed + 1)
        #expect(stepped !== original)
        let snapshot = try macSnapshotSlot(1, game: game, paths: paths)
        let preview = try #require(snapshot.preview.flatMap { SnapshotPreview.decode($0) })
        #expect(try macSnapshotPixels(preview) == macSnapshotPixels(stepped))
    }

    @Test @MainActor
    func macAsyncSnapshotSuspendsAnActiveGameAndResumesIt() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "handheld-live-snapshot-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = StudioPaths(data: root)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([macSnapshotFixture("varooom-3d.gba")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        try await waitForMacSnapshotCondition("The GBA game did not start advancing frames") {
            runtime.completedCoreFrames >= 2
        }

        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await waitForMacSnapshotCondition("The worker did not enter the active-game gate") { gate.isHoldingWorker }
        let save = Task { @MainActor in try await runtime.saveSnapshot(1) }
        try await waitForMacSnapshotCondition("The playing game did not suspend for the save") {
            runtime.isSnapshotOperationInProgress && gate.isHoldingWorker
        }
        let frozenFrames = runtime.completedCoreFrames
        // Cross several RunLoop timer ticks while the worker cannot accept another call.
        try await Task.sleep(for: .milliseconds(100))
        #expect(gate.isHoldingWorker)
        #expect(runtime.isSnapshotOperationInProgress)
        #expect(runtime.completedCoreFrames == frozenFrames)
        gate.release()
        try await save.value

        #expect(!runtime.paused)
        #expect(!runtime.isSnapshotOperationInProgress)
        try await waitForMacSnapshotCondition("The playing game did not resume after the save") {
            runtime.completedCoreFrames > frozenFrames
        }
    }

    @Test @MainActor
    func macAsyncSnapshotKeepsMainActorResponsiveAndRoundTripsState() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "handheld-async-snapshot-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = StudioPaths(data: root)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([macSnapshotFixture("varooom-3d.gba")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        try await waitForMacSnapshotCondition("GBA did not produce its first frame") { runtime.video.frame != nil }
        runtime.togglePause()
        runtime.advanceOneFrame()
        let originalImage = try #require(runtime.video.frame?.full)
        let originalPixels = try macSnapshotPixels(originalImage)

        let saveGate = MacCoreWorkerGate()
        defer { saveGate.release() }
        try await waitForMacSnapshotCondition("The worker did not enter the save gate") { saveGate.isHoldingWorker }
        let save = Task { @MainActor in try await runtime.saveSnapshot(1) }
        try await waitForMacSnapshotCondition("The save did not suspend while the worker was busy") {
            runtime.isSnapshotOperationInProgress && saveGate.isHoldingWorker
        }
        #expect(runtime.paused)
        #expect(runtime.video.frame?.full === originalImage)
        saveGate.release()
        try await save.value
        #expect(!runtime.isSnapshotOperationInProgress)
        #expect(runtime.slots.map(\.id) == [1])
        #expect(runtime.slots.first?.preview != nil)
        let original = try macSnapshotSlot(1, game: game, paths: paths)
        #expect(!original.bytes.isEmpty)
        #expect(original.preview != nil)

        for _ in 0..<12 { runtime.advanceOneFrame() }
        try await runtime.saveSnapshot(2)
        let advanced = try macSnapshotSlot(2, game: game, paths: paths)
        let capturedCycles = try macSnapshotCycles(original)
        #expect(try macSnapshotCycles(advanced) != capturedCycles)

        let loadGate = MacCoreWorkerGate()
        defer { loadGate.release() }
        try await waitForMacSnapshotCondition("The worker did not enter the load gate") { loadGate.isHoldingWorker }
        let load = Task { @MainActor in try await runtime.loadSnapshot(1) }
        try await waitForMacSnapshotCondition("The load did not suspend while the worker was busy") {
            runtime.isSnapshotOperationInProgress && loadGate.isHoldingWorker
        }
        loadGate.release()
        try await load.value
        #expect(!runtime.isSnapshotOperationInProgress)
        #expect(runtime.paused)
        let restored = try #require(runtime.video.frame?.full)
        #expect(try macSnapshotPixels(restored) == originalPixels)
        try await runtime.saveSnapshot(3)
        #expect(try macSnapshotCycles(macSnapshotSlot(3, game: game, paths: paths)) == capturedCycles)

        let foreign = Snapshot(coreID: original.coreID, romID: "different-rom", date: .now,
                               bytes: advanced.bytes, preview: nil)
        let rejectedSlot = paths.gameDirectory(game).appending(path: "Slot 2.state")
        try SnapshotStore.write(foreign, to: rejectedSlot)
        await #expect(throws: SnapshotStore.Failure.incompatible) { try await runtime.loadSnapshot(2) }

        try Data("Unreadable snapshot payload".utf8).write(to: rejectedSlot)
        await #expect(throws: SnapshotStore.Failure.malformed) { try await runtime.loadSnapshot(2) }

        try FileManager.default.removeItem(at: rejectedSlot)
        await #expect(throws: SnapshotStore.Failure.missing) { try await runtime.loadSnapshot(2) }
        #expect(!runtime.isSnapshotOperationInProgress)
        #expect(runtime.video.frame?.full === restored)
        try await runtime.saveSnapshot(3)
        #expect(try macSnapshotCycles(macSnapshotSlot(3, game: game, paths: paths)) == capturedCycles)
    }

    @Test @MainActor
    func macAsyncSnapshotCompletionCannotReplaceReopenedGameState() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "handheld-snapshot-reopen-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = StudioPaths(data: root)
        let library = Library(paths: paths)
        let first = try #require(try library.insert([macSnapshotFixture("varooom-3d.gba")]))
        let second = try #require(try library.insert([macSnapshotFixture("conways-conquerors.gbc")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(first)
        try await waitForMacSnapshotCondition("GBA did not produce a preview to use in the old session") {
            runtime.video.frame != nil
        }
        runtime.togglePause()
        try await runtime.saveSnapshot(1)

        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await waitForMacSnapshotCondition("The worker did not enter the reopen gate") { gate.isHoldingWorker }
        let load = Task { @MainActor in try await runtime.loadSnapshot(1) }
        try await waitForMacSnapshotCondition("The old session did not begin loading") {
            runtime.isSnapshotOperationInProgress && gate.isHoldingWorker
        }

        await #expect(throws: StudioError.self) { try await runtime.closeInBackground() }
        await #expect(throws: StudioError.self) { try await runtime.openInBackground(second) }
        #expect(gate.isHoldingWorker && runtime.game?.id == first.id && runtime.isSnapshotOperationInProgress)

        // The last-resort termination callback can retire the old core before its snapshot
        // completion gets another turn on MainActor.
        gate.release()
        runtime.terminate()
        #expect(runtime.game == nil)
        try await runtime.openInBackground(second)
        runtime.togglePause()
        let reopenedStatus = runtime.status
        let reopenedFrame = try #require(runtime.video.frame?.full)
        await #expect(throws: CancellationError.self) { try await load.value }
        let picture = try #require(runtime.video.frame?.full)
        #expect(picture === reopenedFrame)
        #expect(picture.width == 160 && picture.height == 144)
        #expect(runtime.game == second)
        #expect(runtime.status == reopenedStatus)
        #expect(runtime.slots.isEmpty)
        #expect(!runtime.isSnapshotOperationInProgress)
    }

    private func macSnapshotFixture(_ name: String) -> URL {
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: ".build/fixtures/\(name)")
    }

    private func macSnapshotSlot(_ slot: Int, game: Game, paths: StudioPaths) throws -> Snapshot {
        let url = paths.gameDirectory(game).appendingPathComponent("Slot \(slot).state")
        return try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url))
    }

    private func macSnapshotCycles(_ snapshot: Snapshot) throws -> UInt32 {
        // mGBA's GBA state header starts with three UInt32 identity fields, then masterCycles.
        // Comparing this counter verifies guest time was restored without requiring audio state to serialize identically.
        let cycleOffset = 3 * MemoryLayout<UInt32>.size
        try #require(snapshot.bytes.count >= cycleOffset + MemoryLayout<UInt32>.size)
        return snapshot.bytes.withUnsafeBytes { buffer in
            UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: cycleOffset, as: UInt32.self))
        }
    }

    private func macSnapshotPixels(_ image: CGImage) throws -> Data {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try #require(context.data), count: context.bytesPerRow * context.height)
    }

    @MainActor
    private func waitForMacSnapshotCondition(_ message: String, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !ready() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(ready(), Comment(rawValue: message))
    }
}
