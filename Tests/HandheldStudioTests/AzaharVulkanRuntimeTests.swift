import AVFoundation
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import Metal
import ModernPlatforms
import ROMCatalog
import Testing
@testable import HandheldStudio

private let stereoROM = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: ".build/azahar-stereo-fixture/stereo.3dsx")
private let cubeROM = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: ".build/azahar-vulkan-qa/cube.cxi")
private let cubePack = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: ".build/azahar-textures-qa/pack", directoryHint: .isDirectory)
private let previousAzaharCores = ProcessInfo.processInfo.environment["HANDHELD_AZAHAR_PREVIOUS_CORES"]
let verifiesSharedMetal = ProcessInfo.processInfo.environment["HANDHELD_VERIFY_SHARED_METAL"] == "1"

extension RuntimeTests {
    @Test(.enabled(if: StudioPaths().threeDSVulkanRenderer() != nil &&
                   FileManager.default.fileExists(atPath: cubeROM.path) &&
                   FileManager.default.fileExists(atPath: cubePack.appending(path: "pack.json").path)))
    @MainActor
    func azaharTexturePackStartsAtNativeScaleAndCanBeDisabled() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "handheld-texture-pack-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([cubeROM]))
        let pack = try #require(ThreeDSTexturePack(for: game, paths: paths))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        try pack.install(from: cubePack)
        try await runtime.openInBackground(game)
        #expect(runtime.threeDSResolution == .native)
        #expect(runtime.threeDSTexturePackActive)
        #expect(throws: StudioError.self) { try pack.remove() }
        _ = try await waitFor3DSFrame(runtime, width: 400, scale: 1) { $0.hasReplacementColors }
        try await runtime.closeInBackground()

        try library.setThreeDSTexturePackEnabled(false, for: game)
        let reopened = Library(paths: paths)
        try await runtime.openInBackground(#require(reopened.selection))
        #expect(!runtime.threeDSTexturePackActive)
        #expect(pack.installedDirectory != nil)
        let fallback = try await waitFor3DSFrame(runtime, width: 400, scale: 1) { _ in true }
        #expect(!fallback.hasReplacementColors)
        try await runtime.closeInBackground()

        try reopened.setThreeDSTexturePackEnabled(true, for: game)
        let installed = try #require(pack.installedDirectory)
        try Data("{}".utf8).write(to: installed.appending(path: "pack.json"), options: .atomic)
        try await runtime.openInBackground(#require(reopened.selection))
        #expect(!runtime.threeDSTexturePackActive)
        #expect(runtime.status == "材质包有损坏或配置无效，本次未启用。")
        _ = try await waitFor3DSFrame(runtime, width: 400, scale: 1) { _ in true }
    }

    @Test(.enabled(if: StudioPaths().threeDSVulkanRenderer() != nil &&
                   FileManager.default.fileExists(atPath: stereoROM.path)))
    @MainActor
    func azaharVulkanRendersBothEyesAndRestoresTouchAcrossRenderers() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "handheld-vulkan-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let imported = try #require(try library.insert([stereoROM]))
        let unifiedCore = try paths.core(ROMPlatform.azaharUnifiedCore)
        let unifiedID = SHA256.hash(data: try Data(contentsOf: unifiedCore, options: .mappedIfSafe)).description
        let stateDirectory = paths.gameDirectory(imported)
        let runtime = Runtime(paths: paths, threeDSPresentation: .raster)
        runtime.muted = true
        defer { runtime.terminate() }

        try library.setThreeDSResolution(.double, for: imported)
        try await runtime.openInBackground(#require(library.selection))
        #expect(runtime.threeDSResolution == .double)
        #expect(runtime.supportsSnapshots)
        _ = try await waitFor3DSFrame(runtime, width: 800, scale: 2) { $0.hasSubpixelCircleEdge(scale: 2) }
        #expect(runtime.video.metalFrame == nil)
        let beforeBlockedMain = runtime.completedCoreFrames
        usleep(400_000)
        #expect(runtime.completedCoreFrames >= beforeBlockedMain + 2)

        runtime.setTouch(CGPoint(x: 67.5, y: 77.5), size: CGSize(width: 320, height: 240))
        _ = try await waitFor3DSFrame(runtime, width: 800, scale: 2) {
            $0.hasTouch(x: 67, y: 77, scale: 2)
        }
        runtime.setTouch(nil, size: .zero)
        try await runtime.saveSnapshot(1)
        let vulkanSnapshot = try JSONDecoder().decode(Snapshot.self,
            from: Data(contentsOf: stateDirectory.appending(path: "Slot 1.state"), options: .mappedIfSafe))
        #expect(vulkanSnapshot.coreID == unifiedID && vulkanSnapshot.coreStateFormat == .azahar)
        try await runtime.closeInBackground()

        try library.setThreeDSResolution(.triple, for: imported)
        try await runtime.openInBackground(#require(library.selection))
        #expect(runtime.threeDSResolution == .triple)
        _ = try await waitFor3DSFrame(runtime, width: 1200, scale: 3) { $0.hasSubpixelCircleEdge(scale: 3) }
        #expect(runtime.video.metalFrame == nil)
        try await runtime.loadSnapshot(1)
        _ = try await waitFor3DSFrame(runtime, width: 1200, scale: 3) {
            $0.hasTouch(x: 67, y: 77, scale: 3)
        }

        #expect(runtime.supportsThreeDSStereo)
        do {
            let gate = MacCoreWorkerGate()
            defer { gate.release() }
            try await gate.waitUntilHeld()
            let probe = MainRunLoopProbe()
            defer { probe.stop() }
            runtime.setThreeDSStereo(.init(mode: .sideBySide, depth: 20))
            runtime.setThreeDSStereo(.init(mode: .sideBySide, depth: 55))
            #expect(runtime.threeDSStereo == .init(mode: .sideBySide, depth: 20))
            runtime.setThreeDSStereo(.init(mode: .sideBySide, depth: 100))
            try await waitForMacCoreTestCondition("Adjusting 3DS depth blocked the run loop while a core frame was pending") {
                gate.isHoldingWorker && probe.ticks >= 4
            }
        }
        let stereo = try await waitFor3DSFrame(runtime, width: 2400, scale: 3) {
            $0.pixel(x: 146 * 3, y: 104 * 3).red > 215 &&
                $0.pixel(x: (400 + 254) * 3, y: 104 * 3).red > 215
        }
        #expect(stereo.pixel(x: (400 + 146) * 3, y: 104 * 3).red < 90)
        runtime.setTouch(CGPoint(x: 235.5, y: 165.5), size: CGSize(width: 320, height: 240))
        _ = try await waitFor3DSFrame(runtime, width: 2400, scale: 3) {
            $0.hasTouch(x: 235, y: 165, scale: 3)
        }
        runtime.setTouch(nil, size: .zero)
        try await runtime.saveSnapshot(2)
        try await runtime.closeInBackground()

        try library.setThreeDSResolution(.native, for: imported)
        try await runtime.openInBackground(#require(library.selection))
        #expect(runtime.threeDSResolution == .native)
        try await runtime.loadSnapshot(2)
        _ = try await waitFor3DSFrame(runtime, width: 400, scale: 1) {
            $0.hasTouch(x: 235, y: 165, scale: 1)
        }
        try await runtime.saveSnapshot(3)
        let softwareSnapshot = try JSONDecoder().decode(Snapshot.self,
            from: Data(contentsOf: stateDirectory.appending(path: "Slot 3.state"), options: .mappedIfSafe))
        #expect(softwareSnapshot.coreID == unifiedID && softwareSnapshot.coreStateFormat == .azahar)
    }

    @Test(.enabled(if: previousAzaharCores != nil && FileManager.default.fileExists(atPath: stereoROM.path)))
    @MainActor
    func unifiedAzaharRestoresThePreviousSignedSoftwareSnapshot() async throws {
        let files = FileManager.default
        let originalOverride = ProcessInfo.processInfo.environment["HANDHELD_CORES"]
        defer {
            if let originalOverride { setenv("HANDHELD_CORES", originalOverride, 1) }
            else { unsetenv("HANDHELD_CORES") }
        }
        let previous = URL(fileURLWithPath: try #require(previousAzaharCores), isDirectory: true)
        let oldName = try #require(ROMPlatform.threeDS.optionalCoreName)
        let oldCore = previous.appending(path: oldName)
        let newCore = try StudioPaths().core(ROMPlatform.azaharUnifiedCore)
        let oldID = SHA256.hash(data: try Data(contentsOf: oldCore, options: .mappedIfSafe)).description
        let newID = SHA256.hash(data: try Data(contentsOf: newCore, options: .mappedIfSafe)).description
        try #require(oldID != newID)

        let directory = files.temporaryDirectory.appending(path: "handheld-azahar-upgrade-\(UUID())")
        defer { try? files.removeItem(at: directory) }
        let resources = directory.appending(path: "Previous/Contents/Resources")
        let oldCores = resources.appending(path: "Cores/arm64")
        try files.createDirectory(at: oldCores, withIntermediateDirectories: true)
        try files.copyItem(at: oldCore, to: oldCores.appending(path: oldName))
        let receipt = previous.deletingLastPathComponent().deletingLastPathComponent().appending(path: "CoreProvenance.json")
        try files.copyItem(at: receipt, to: resources.appending(path: receipt.lastPathComponent))

        let paths = StudioPaths(data: directory.appending(path: "Studio"))
        let library = Library(paths: paths)
        let game = try #require(try library.insert([stereoROM]))
        let location = paths.gameDirectory(game)
        let runtime = Runtime(paths: paths, threeDSPresentation: .raster)
        runtime.muted = true
        defer { runtime.terminate() }
        setenv("HANDHELD_CORES", oldCores.path, 1)
        try await runtime.openInBackground(game)
        runtime.setTouch(CGPoint(x: 67.5, y: 77.5), size: CGSize(width: 320, height: 240))
        _ = try await waitFor3DSFrame(runtime, width: 400, scale: 1) { $0.hasTouch(x: 67, y: 77, scale: 1) }
        runtime.setTouch(nil, size: .zero)
        try await runtime.saveSnapshot(1)
        try await runtime.closeInBackground()
        let saved = try JSONDecoder().decode(Snapshot.self,
            from: Data(contentsOf: location.appending(path: "Slot 1.state"), options: .mappedIfSafe))
        #expect(saved.coreID == oldID && saved.coreStateFormat == .azahar)

        setenv("HANDHELD_CORES", newCore.deletingLastPathComponent().path, 1)
        try await runtime.openInBackground(game)
        _ = try await waitFor3DSFrame(runtime, width: 400, scale: 1) { !$0.hasTouch(x: 67, y: 77, scale: 1) }
        #expect(runtime.slots.map(\.id) == [1])
        try await runtime.loadSnapshot(1)
        _ = try await waitFor3DSFrame(runtime, width: 400, scale: 1) { $0.hasTouch(x: 67, y: 77, scale: 1) }
        try await runtime.saveSnapshot(2)
        let resumed = try JSONDecoder().decode(Snapshot.self,
            from: Data(contentsOf: location.appending(path: "Slot 2.state"), options: .mappedIfSafe))
        #expect(resumed.coreID == newID && resumed.coreStateFormat == .azahar)
    }

    @Test(.enabled(if: StudioPaths().enhancedCore(for: .threeDS) != nil &&
                   FileManager.default.fileExists(atPath: stereoROM.path)))
    @MainActor
    func macAsyncSnapshotLoadsAnAlternateThreeDSBackup() async throws {
        let directory = try makeThreeDSCompressionTestFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let compressed = directory.appending(path: "Stereo.z3dsx")
        let guest = try Data(contentsOf: stereoROM)
        try makeThreeDSCompressionTestImage(guest, magic: Data("3DSX".utf8), frameLength: 65_536).write(to: compressed)
        let paths = StudioPaths(data: directory.appending(path: "Studio"))
        let library = Library(paths: paths)
        let raw = try #require(try library.insert([stereoROM]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        try await runtime.openInBackground(raw)
        _ = try await waitFor3DSFrame(runtime, width: 400, scale: 1) { _ in true }
        runtime.setTouch(CGPoint(x: 67.5, y: 77.5), size: CGSize(width: 320, height: 240))
        _ = try await waitFor3DSFrame(runtime, width: 400, scale: 1) { $0.hasTouch(x: 67, y: 77, scale: 1) }
        runtime.setTouch(nil, size: .zero)
        try await runtime.saveSnapshot(1)
        try await runtime.closeInBackground()

        try await library.switchThreeDSRepresentation(of: raw, to: compressed)
        let packed = try #require(library.selection)
        #expect(packed.id == raw.id)
        try await runtime.openInBackground(packed)
        #expect(runtime.slots.isEmpty)
        #expect(runtime.alternateThreeDSSlots.map(\.id) == [1])
        _ = try await waitFor3DSFrame(runtime, width: 400, scale: 1) { !$0.hasTouch(x: 67, y: 77, scale: 1) }

        try await runtime.loadSnapshot(1, alternateThreeDSBackup: true)
        let restoredAt = runtime.completedCoreFrames
        _ = try await waitFor3DSFrame(runtime, width: 400, scale: 1) {
            runtime.completedCoreFrames >= restoredAt + 2 && $0.hasTouch(x: 67, y: 77, scale: 1)
        }
        #expect(runtime.slots.isEmpty)
        #expect(!runtime.isSnapshotOperationInProgress)
    }

    @Test(.enabled(if: verifiesSharedMetal && StudioPaths().threeDSVulkanRenderer() != nil &&
                   FileManager.default.fileExists(atPath: stereoROM.path)))
    @MainActor
    func azaharVulkanSharesStableMetalLeaseWhileCapturingOnDemand() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "handheld-metal-lease-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([stereoROM]))
        let runtime = Runtime(paths: paths, threeDSPresentation: .automatic)
        runtime.muted = true
        defer { runtime.terminate() }
        try library.setThreeDSResolution(.triple, for: game)
        try await runtime.openInBackground(#require(library.selection))
        #expect(runtime.threeDSResolution == .triple)
        let session = try #require(runtime.snapshotSessionIdentity)

        let queue = try await verifySharedMetalLeaseRemainsStableAcrossTouchChanges(runtime)
        let screenshot = directory.appending(path: "vulkan-metal-screenshot.png")
        let screenshotSequence = try await verifyPausedMetalScreenshot(runtime, to: screenshot, queue: queue)
        try await runtime.saveSnapshot(1)
        #expect(runtime.slots.first?.id == 1 && runtime.slots.first?.preview != nil)
        runtime.togglePause()
        let beforeRecording = try await waitForSharedMetalFrame(runtime, stage: "playback after CPU capture") {
            $0.sequence > screenshotSequence
        }.sequence

        let movie = directory.appending(path: "vulkan-metal-recording.mp4")
        try await runtime.startRecording(to: movie, sessionID: session)
        let recordingStart = runtime.completedCoreFrames
        let recordingDeadline = ContinuousClock.now + .seconds(3)
        while runtime.completedCoreFrames < recordingStart + 14, runtime.recordingState == .recording,
              ContinuousClock.now < recordingDeadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        try #require(runtime.recordingState == .recording, Comment(rawValue: runtime.recordingError ?? "MP4 stopped early"))
        #expect(runtime.completedCoreFrames >= recordingStart + 14)
        #expect(runtime.video.metalFrame == nil)
        let recordingFrame = try #require(runtime.video.frame)
        #expect(recordingFrame.width == 1_200 && recordingFrame.height == 1_440)
        #expect(recordingFrame.pixels?.count == 1_200 * 1_440 * 4)
        let afterGate = try await verifyCaptureKeepsMainRunLoopResponsive(runtime)
        let resumeDeadline = ContinuousClock.now + .seconds(3)
        while runtime.completedCoreFrames < afterGate + 2, runtime.recordingState == .recording,
              ContinuousClock.now < resumeDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(runtime.completedCoreFrames >= afterGate + 2, "MP4 capture did not resume after the core queue opened")
        var finished = false
        runtime.stopRecording { finished = true }
        try await waitForMacCoreTestCondition("The Vulkan MP4 recording did not finish", timeout: .seconds(8)) { finished }
        #expect(runtime.recordingState == .idle)
        #expect(runtime.recordingError == nil)
        let asset = AVURLAsset(url: movie)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 1_200, height: 1_440))
        let duration = try await asset.load(.duration).seconds
        #expect(duration >= 0.15)
        runtime.setTouch(CGPoint(x: 205.5, y: 95.5), size: CGSize(width: 320, height: 240))
        _ = try await waitForSharedMetalFrame(runtime, stage: "new touch after recording") { lease in
            guard lease.sequence > beforeRecording else { return false }
            return try await self.metalPixel(lease, touchX: 205, touchY: 95, queue: queue).isTouchMarker
        }

        runtime.setTouch(CGPoint(x: 125.5, y: 125.5), size: CGSize(width: 320, height: 240))
        _ = try await waitForSharedMetalFrame(runtime, stage: "changed touch before loading snapshot") {
            try await self.metalPixel($0, touchX: 125, touchY: 125, queue: queue).isTouchMarker
        }
        runtime.togglePause()
        try await runtime.loadSnapshot(1)
        #expect(runtime.paused)
        #expect(runtime.video.metalFrame == nil)
        let preview = try #require(runtime.video.frame)
        #expect(preview.pixels == nil)
        #expect(try screenshotPixel(#require(preview.full), touchX: 235, touchY: 165, scale: 3).isTouchMarker)
        runtime.togglePause()
        _ = try await waitForSharedMetalFrame(runtime, stage: "restored touch after resuming Metal") {
            try await self.metalPixel($0, touchX: 235, touchY: 165, queue: queue).isTouchMarker
        }

        runtime.setTouch(CGPoint(x: 125.5, y: 125.5), size: CGSize(width: 320, height: 240))
        _ = try await waitForSharedMetalFrame(runtime, stage: "new touch just before disabling Metal") {
            try await self.metalPixel($0, touchX: 125, touchY: 125, queue: queue).isTouchMarker
        }
        do {
            let displayed = try await pauseOnSharedMetalFrame(runtime, stage: "CPU fallback")
            #expect(runtime.paused)
            let completed = runtime.completedCoreFrames
            let pixel = try await metalPixel(displayed, touchX: 125, touchY: 125, queue: queue)
            #expect(pixel.isTouchMarker)
            runtime.disableDirectMetalPresentation()
            try await waitForMacCoreTestCondition("The paused Metal sequence did not transition to raster") {
                runtime.video.metalFrame == nil && runtime.videoSequence == displayed.sequence
            }
            _ = try await waitFor3DSFrame(runtime, width: 1_200, scale: 3) { $0.hasTouch(x: 125, y: 125, scale: 3) }
            let raster = try #require(runtime.video.frame)
            #expect(try screenshotPixel(#require(raster.full), touchX: 125, touchY: 125, scale: 3) == pixel)
            #expect(runtime.videoSequence == displayed.sequence)
            #expect(runtime.completedCoreFrames == completed)
        }
        runtime.togglePause()
        runtime.setTouch(CGPoint(x: 85.5, y: 145.5), size: CGSize(width: 320, height: 240))
        _ = try await waitFor3DSFrame(runtime, width: 1_200, scale: 3) { $0.hasTouch(x: 85, y: 145, scale: 3) }
        #expect(runtime.video.metalFrame == nil)
        #expect(runtime.snapshotSessionIdentity == session)

        try await runtime.closeInBackground()
        #expect(runtime.video.metalFrame == nil)
        #expect(runtime.video.frame == nil)

        try await runtime.openInBackground(#require(library.selection))
        #expect(runtime.snapshotSessionIdentity != session)
        runtime.setTouch(CGPoint(x: 67.5, y: 77.5), size: CGSize(width: 320, height: 240))
        let closeLease = try await waitForSharedMetalFrame(runtime, stage: "touch before closing the new automatic session") {
            try await self.metalPixel($0, touchX: 67, touchY: 77, queue: queue).isTouchMarker
        }
        #expect(closeLease.width == 1_200 && closeLease.height == 1_440)
        let pixelBeforeClose = try await metalPixel(closeLease, touchX: 67, touchY: 77, queue: queue)
        #expect(pixelBeforeClose.isTouchMarker)
        try await runtime.closeInBackground()
        #expect(runtime.video.metalFrame == nil)
        #expect(runtime.video.frame == nil)
        let pixelAfterClose = try await metalPixel(closeLease, touchX: 67, touchY: 77, queue: queue)
        #expect(pixelAfterClose == pixelBeforeClose)
    }

    @MainActor
    private func verifySharedMetalLeaseRemainsStableAcrossTouchChanges(_ runtime: Runtime) async throws -> any MTLCommandQueue {
        let queue: any MTLCommandQueue
        do {
            let initial = try await waitForSharedMetalFrame(runtime, stage: "initial frame") { _ in true }
            #expect(initial.width == 1_200 && initial.height == 1_440)
            #expect(initial.readyValue > 0)
            queue = try #require(initial.texture.device.makeCommandQueue())
        }
        runtime.setTouch(CGPoint(x: 67.5, y: 77.5), size: CGSize(width: 320, height: 240))
        let first = try await waitForSharedMetalFrame(runtime, stage: "first touch pixel") {
            try await self.metalPixel($0, touchX: 67, touchY: 77, queue: queue).isTouchMarker
        }
        let firstPixel = try await metalPixel(first, touchX: 67, touchY: 77, queue: queue)
        #expect(firstPixel.isTouchMarker)

        runtime.setTouch(CGPoint(x: 235.5, y: 165.5), size: CGSize(width: 320, height: 240))
        let minimumSequence = first.sequence + 8
        let second = try await waitForSharedMetalFrame(runtime, stage: "later touch pixel") { lease in
            guard lease.sequence >= minimumSequence else { return false }
            return try await self.metalPixel(lease, touchX: 235, touchY: 165, queue: queue).isTouchMarker
        }
        let differentTexture = second.texture !== first.texture
        #expect(differentTexture)
        let unchangedPixel = try await metalPixel(first, touchX: 67, touchY: 77, queue: queue)
        #expect(unchangedPixel == firstPixel)
        // Return only the queue so the frame leases stay scoped to the touch comparison.
        return queue
    }

    @MainActor
    private func verifyPausedMetalScreenshot(_ runtime: Runtime, to screenshot: URL,
                                             queue: any MTLCommandQueue) async throws -> UInt64 {
        let displayed = try await pauseOnSharedMetalFrame(runtime, stage: "screenshot")
        #expect(runtime.paused)
        let completed = runtime.completedCoreFrames
        let sequence = displayed.sequence
        let pixel = try await metalPixel(displayed, touchX: 235, touchY: 165, queue: queue)
        #expect(pixel.isTouchMarker)
        let sessionID = try #require(runtime.snapshotSessionIdentity)
        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        let probe = MainRunLoopProbe()
        defer { probe.stop() }
        var started = false
        let export = Task { @MainActor in
            started = true
            try await runtime.screenshot(to: screenshot, sessionID: sessionID)
        }
        do {
            try await waitForMacCoreTestCondition("The paused Vulkan screenshot blocked the main run loop behind the core gate") {
                started && gate.isHoldingWorker && probe.ticks >= 4
            }
            #expect(!FileManager.default.fileExists(atPath: screenshot.path))
        } catch {
            gate.release()
            _ = await export.result
            throw error
        }
        gate.release()
        try await export.value
        let source = try #require(CGImageSourceCreateWithURL(screenshot as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 1_200 && image.height == 1_440)
        #expect(try screenshotPixel(image, touchX: 235, touchY: 165, scale: 3) == pixel)
        let preservedLease = runtime.video.metalFrame === displayed
        #expect(preservedLease)
        #expect(runtime.videoSequence == sequence)
        #expect(runtime.completedCoreFrames == completed)
        return sequence
    }

    @MainActor
    private func pauseOnSharedMetalFrame(_ runtime: Runtime, stage: String) async throws -> MacMetalFrame {
        for _ in 0..<60 {
            if let displayed = runtime.video.metalFrame {
                runtime.togglePause()
                try await waitForMacCoreTestCondition("The in-flight display frame did not retire after pausing") {
                    !runtime.hasContinuousFrameInFlight
                }
                #expect(runtime.video.metalFrame === displayed)
                return displayed
            }
            try await Task.sleep(for: .milliseconds(60))
        }
        throw StudioError("The 3DS guest did not present a shared Metal frame for \(stage).")
    }

    @MainActor
    private func verifyCaptureKeepsMainRunLoopResponsive(_ runtime: Runtime) async throws -> UInt64 {
        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        try await waitForMacCoreTestCondition("Vulkan capture did not queue a frame behind the gate") {
            gate.isHoldingWorker && runtime.hasPendingCaptureFrame
        }

        let probe = MainRunLoopProbe()
        defer { probe.stop() }
        // Let earlier frame deliveries settle before measuring a blocked capture tick.
        try await Task.sleep(for: .milliseconds(30))
        try #require(gate.isHoldingWorker, "MP4 capture blocked the main actor waiting for the core queue")
        let frozenFrames = runtime.completedCoreFrames
        let ticksBefore = probe.ticks
        let deadline = ContinuousClock.now + .milliseconds(500)
        while probe.ticks < ticksBefore + 4, gate.isHoldingWorker, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(gate.isHoldingWorker)
        #expect(probe.ticks >= ticksBefore + 4)
        #expect(runtime.completedCoreFrames == frozenFrames)
        #expect(runtime.recordingState == .recording)
        return frozenFrames
    }

    @MainActor
    private func waitForSharedMetalFrame(_ runtime: Runtime, stage: String,
                                         where matches: (MacMetalFrame) async throws -> Bool) async throws -> MacMetalFrame {
        let initialFrames = runtime.completedCoreFrames
        let initialSequence = runtime.videoSequence
        for _ in 0..<60 {
            if let frame = runtime.video.metalFrame, try await matches(frame) { return frame }
            try await Task.sleep(for: .milliseconds(60))
        }
        let metalSequence = runtime.video.metalFrame.map { String($0.sequence) } ?? "none"
        let firstSequence = initialSequence.map { String($0) } ?? "none"
        let latestSequence = runtime.videoSequence.map { String($0) } ?? "none"
        let details = "Metal sequence \(metalSequence), video sequence \(firstSequence) to \(latestSequence), " +
            "guest frames \(initialFrames) to \(runtime.completedCoreFrames), paused \(runtime.paused), " +
            "capture \(runtime.recordingState), in-flight capture \(runtime.hasPendingCaptureFrame), status \(runtime.status ?? "none")"
        throw StudioError("The 3DS guest timed out at shared Metal stage \(stage). \(details).")
    }

    private struct MetalPixel: Equatable {
        let red: UInt8
        let green: UInt8
        let blue: UInt8

        var isTouchMarker: Bool {
            abs(Int(red) - 80) <= 3 && abs(Int(green) - 217) <= 3 && abs(Int(blue) - 150) <= 3
        }
    }

    private func screenshotPixel(_ image: CGImage, touchX: Int, touchY: Int, scale: Int) throws -> MetalPixel {
        let x = (image.width - 320 * scale) / 2 + touchX * scale + scale / 2
        let y = (240 + touchY) * scale + scale / 2
        let cropped = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { pixel in
            let context = try #require(CGContext(data: pixel.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                 bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return MetalPixel(red: bytes[0], green: bytes[1], blue: bytes[2])
    }

    @MainActor
    private func metalPixel(_ frame: MacMetalFrame, touchX: Int, touchY: Int,
                            queue: any MTLCommandQueue) async throws -> MetalPixel {
        let buffer = try #require(queue.device.makeBuffer(length: 256, options: .storageModeShared))
        let command = try #require(queue.makeCommandBuffer())
        command.encodeWaitForEvent(try #require(frame.readyEvent), value: frame.readyValue)
        let blit = try #require(command.makeBlitCommandEncoder())
        let nativeX = (frame.width - 320 * 3) / 2 + touchX * 3 + 1
        let nativeY = (240 + touchY) * 3 + 1
        let textureY = frame.bottomLeftOrigin ? frame.height - nativeY - 1 : nativeY
        blit.copy(from: frame.texture, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: nativeX, y: textureY, z: 0),
                  sourceSize: MTLSize(width: 1, height: 1, depth: 1), to: buffer,
                  destinationOffset: 0, destinationBytesPerRow: 256, destinationBytesPerImage: 256)
        blit.endEncoding()
        command.addCompletedHandler { _ in withExtendedLifetime(frame) {} }
        command.commit()

        let deadline = ContinuousClock.now + .seconds(2)
        while command.status != .completed, command.status != .error, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(command.status == .completed, "Metal did not complete after waiting for the Vulkan signal")
        let bytes = buffer.contents().assumingMemoryBound(to: UInt8.self)
        if frame.texture.pixelFormat == .bgra8Unorm {
            return MetalPixel(red: bytes[2], green: bytes[1], blue: bytes[0])
        }
        return MetalPixel(red: bytes[0], green: bytes[1], blue: bytes[2])
    }

    @MainActor
    private func waitFor3DSFrame(_ runtime: Runtime, width: Int, scale: Int,
                                 where matches: (VulkanPicture) -> Bool) async throws -> VulkanPicture {
        for _ in 0..<50 {
            if let frame = runtime.video.frame, frame.width == width, frame.height == 480 * scale,
               frame.top?.width == width, frame.top?.height == 240 * scale,
               frame.touch?.width == 320 * scale, frame.touch?.height == 240 * scale,
               let image = frame.full, let picture = VulkanPicture(image), matches(picture) {
                return picture
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw StudioError("The Vulkan sample did not render the expected \(width)×\(480 * scale) frame. \(runtime.status ?? "")")
    }
}

private struct VulkanPicture {
    let width: Int
    let stride: Int
    let bytes: Data

    init?(_ image: CGImage) {
        guard let data = image.dataProvider?.data else { return nil }
        width = image.width
        stride = image.bytesPerRow
        bytes = data as Data
    }

    func pixel(x: Int, y: Int) -> (red: UInt8, green: UInt8, blue: UInt8) {
        let start = y * stride + 4 * x
        return (bytes[start], bytes[start + 1], bytes[start + 2])
    }

    func hasTouch(x: Int, y: Int, scale: Int) -> Bool {
        let point = pixel(x: (width - 320 * scale) / 2 + x * scale + scale / 2,
                          y: (240 + y) * scale + scale / 2)
        return abs(Int(point.red) - 80) <= 3 && abs(Int(point.green) - 217) <= 3 && abs(Int(point.blue) - 150) <= 3
    }

    var hasReplacementColors: Bool {
        var magenta = 0
        var cyan = 0
        for y in Swift.stride(from: 0, to: 240, by: 4) {
            for x in Swift.stride(from: 0, to: width, by: 4) {
                let color = pixel(x: x, y: y)
                if color.red > 215 && color.green < 37 && (171...252).contains(color.blue) { magenta += 1 }
                if color.red < 37 && color.green > 180 && color.blue > 210 { cyan += 1 }
            }
        }
        return magenta > 50 && cyan > 50
    }

    func hasSubpixelCircleEdge(scale: Int) -> Bool {
        for y in 34..<82 {
            for x in 174..<226 {
                var background = false
                var circle = false
                for row in 0..<scale {
                    for column in 0..<scale {
                        let value = pixel(x: x * scale + column, y: y * scale + row).red
                        if (18...22).contains(value) { background = true }
                        if (113...117).contains(value) { circle = true }
                    }
                }
                if background && circle { return true }
            }
        }
        return false
    }
}
