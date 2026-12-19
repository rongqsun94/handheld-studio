import AppKit
import AVFoundation
import ImageIO
import MetalKit
import StudioCoreSupport
import SwiftUI
import Testing
@testable import HandheldStudio

private let stereoFixture = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: ".build/azahar-stereo-fixture/stereo.3dsx")

@Suite(.serialized)
struct MacSoftwareMetalRuntimeTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANDHELD_VERIFY_SOFTWARE_METAL"] == "1"))
    @MainActor
    func soloSoftwareMetalPreservesThePausedPictureWhenFallingBack() async throws {
        try #require(SoftwareMetalDisplay.isAvailable, "The mounted test requires a supported Metal device.")
        try #require(EmulationPerformance.isConfigured, "Set HANDHELD_PERF_REPORT to collect frame counters.")
        let application = NSApplication.shared
        let wasProhibited = application.activationPolicy() == .prohibited
        if wasProhibited { try #require(application.setActivationPolicy(.accessory)) }
        defer { if wasProhibited { application.setActivationPolicy(.prohibited) } }

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "handheld-mac-software-metal-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let fixtures = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures", directoryHint: .isDirectory)

        let samples = [("dmg-acid2.gb", 160, 144), ("conways-conquerors.gbc", 160, 144),
                       ("varooom-3d.gba", 240, 160), ("quina.nds", 256, 384)]
        for (file, width, height) in samples {
            let game = try #require(try library.insert([fixtures.appending(path: file)]))
            try await verifyPresentation(game, width: width, height: height, paths: paths)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANDHELD_VERIFY_SOFTWARE_METAL"] == "1" &&
                   FileManager.default.fileExists(atPath: stereoFixture.path) &&
                   StudioPaths().enhancedCore(for: .threeDS) != nil))
    @MainActor
    func nativeSoftware3DSMetalPreservesStereoTouchAndPausedFallback() async throws {
        try #require(SoftwareMetalDisplay.isAvailable)
        try #require(EmulationPerformance.isConfigured)
        let application = NSApplication.shared
        let wasProhibited = application.activationPolicy() == .prohibited
        if wasProhibited { try #require(application.setActivationPolicy(.accessory)) }
        defer { if wasProhibited { application.setActivationPolicy(.prohibited) } }

        let directory = FileManager.default.temporaryDirectory.appending(path: "handheld-3ds-software-metal-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([stereoFixture]))
        let runtime = Runtime(paths: paths, threeDSPresentation: .automatic)
        runtime.muted = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 660),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let preferencesName = "HandheldStudioTests.software-3ds.\(UUID())"
        let preferences = try #require(UserDefaults(suiteName: preferencesName))
        let host = NSHostingView(rootView: PlayerView(runtime: runtime, game: game, onClose: {})
            .defaultAppStorage(preferences))
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.center()
        window.orderFrontRegardless()
        defer {
            runtime.terminate()
            window.close()
            preferences.removePersistentDomain(forName: preferencesName)
        }

        try await runtime.openInBackground(game)
        let session = try #require(runtime.snapshotSessionIdentity)
        let performance = try await waitForPresentation(runtime, in: host, stage: "native software 3DS")
        #expect(runtime.threeDSResolution == .native && !runtime.threeDSTexturePackActive)
        #expect(!runtime.directMetalEnabled && runtime.video.metalFrame == nil)
        let monoView = try #require(metalView(in: host))
        #expect(monoView.bounds.height > monoView.bounds.width)
        try #require(runtime.supportsThreeDSStereo)
        #expect(runtime.threeDSStereo.mode == .off)
        let monoTouch = CGRect(x: 40, y: 240, width: 320, height: 240)
        let stereoTouch = CGRect(x: 240, y: 240, width: 320, height: 240)
        runtime.setTouch(CGPoint(x: 67.5, y: 77.5), size: monoTouch.size)
        try await waitForSoftware3DSFrame(runtime, topWidth: 400, lower: monoTouch, stage: "2D touch") { picture in
            pixel(picture, x: 195, y: 104).x > 235 &&
                isTouchMarker(pixel(picture, x: 40 + 67, y: 240 + 77))
        }
        runtime.setTouch(nil, size: .zero)

        runtime.setThreeDSStereo(.init(mode: .sideBySide, depth: 100))
        try await waitForSoftware3DSFrame(runtime, topWidth: 800, lower: stereoTouch, stage: "both eyes") { picture in
            pixel(picture, x: 146, y: 104).x > 235 && pixel(picture, x: 400 + 146, y: 104).x < 50 &&
                pixel(picture, x: 400 + 254, y: 104).x > 235
        }
        try await waitForMacCoreTestCondition("The mounted 3DS player did not widen its stacked layout") {
            guard let view = metalView(in: host) else { return false }
            return view.bounds.width > view.bounds.height
        }
        runtime.setTouch(CGPoint(x: 235.5, y: 165.5), size: stereoTouch.size)
        try await waitForSoftware3DSFrame(runtime, topWidth: 800, lower: stereoTouch, stage: "stereo touch") { picture in
            isTouchMarker(pixel(picture, x: 240 + 235, y: 240 + 165))
        }
        runtime.setTouch(nil, size: .zero)

        runtime.setThreeDSStereo(.init(mode: .anaglyph, depth: 100))
        try await waitForSoftware3DSFrame(runtime, topWidth: 400, lower: monoTouch, stage: "red/cyan composition") { picture in
            let red = pixel(picture, x: 146, y: 104)
            let cyan = pixel(picture, x: 254, y: 104)
            return red.x > 235 && red.y < 50 && red.z < 50 && cyan.x < 50 && cyan.y > 235 && cyan.z > 235 &&
                isTouchMarker(pixel(picture, x: 40 + 235, y: 240 + 165))
        }
        #expect(performance.report(source: "software-3ds-test", targetFPS: nil).presentationCopies == 0)

        if ProcessInfo.processInfo.environment["HANDHELD_VERIFY_SOFTWARE_3DS_ATLAS"] == "1" {
            try await checkAnaglyphRecording(runtime, session: session, directory: directory)
        }

        runtime.togglePause()
        try await waitForMacCoreTestCondition("The paused 3DS core still had a frame in flight") {
            !runtime.hasContinuousFrameInFlight
        }
        let sequence = try #require(runtime.videoSequence)
        let pausedFrames = runtime.completedCoreFrames
        let visible = try #require(runtime.video.frame)
        let pausedPixels = try #require(visible.softwareRaster?.copyForCPU()).pixels
        let copiesBeforeScreenshot = performance.report(source: "software-3ds-test", targetFPS: nil).presentationCopies
        let screenshot = directory.appending(path: "3ds-anaglyph.png")
        try await runtime.screenshot(to: screenshot, sessionID: session)
        let source = try #require(CGImageSourceCreateWithURL(screenshot as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 400 && image.height == 480)
        #expect(runtime.video.frame === visible)
        #expect(performance.report(source: "software-3ds-test", targetFPS: nil).presentationCopies == copiesBeforeScreenshot + 1)
        try await runtime.saveSnapshot(1)
        let preview = try #require(runtime.slots.first?.preview)
        #expect(preview.size == CGSize(width: 400, height: 480))

        runtime.disableSoftwareMetalPresentation()
        try await waitForMacCoreTestCondition("Paused 3DS fallback did not prepare the retained picture") {
            runtime.video.frame?.softwareRaster == nil
        }
        let fallback = try #require(runtime.video.frame)
        #expect(!runtime.softwareMetalEnabled && fallback.softwareRaster == nil)
        #expect(runtime.videoSequence == sequence && runtime.completedCoreFrames == pausedFrames)
        #expect(fallback.pixels == pausedPixels)
        #expect(fallback.top?.width == 400 && fallback.top?.height == 240)
        #expect(fallback.touch?.width == 320 && fallback.touch?.height == 240)
        try await waitForMacCoreTestCondition("The mounted 3DS player kept its Metal view after fallback") {
            !containsMetalView(host)
        }
        runtime.togglePause()
        try await waitForMacCoreTestCondition("The 3DS core did not continue in CoreGraphics") {
            (runtime.videoSequence ?? 0) > sequence && runtime.video.frame?.touch?.width == 320 &&
                !containsMetalView(host)
        }
        try await runtime.closeInBackground()
    }

    @MainActor
    private func checkAnaglyphRecording(_ runtime: Runtime, session: UUID, directory: URL) async throws {
        let atlas = "The software 3DS renderer did not deliver the split-eye atlas"
        try await waitForMacCoreTestCondition(atlas, timeout: .seconds(8)) {
            runtime.video.frame?.softwareRaster?.anaglyph != nil
        }
        let initial = try #require(runtime.video.frame?.softwareRaster)
        #expect(initial.anaglyph?.left.size == CGSize(width: 400, height: 240))
        #expect(initial.anaglyph?.right.size == CGSize(width: 400, height: 240))
        #expect(initial.anaglyph?.touch.size == CGSize(width: 320, height: 240))
        #expect(initial.height > 480)

        let movie = directory.appending(path: "3ds-anaglyph.mp4")
        try await runtime.startRecording(to: movie, sessionID: session)
        let startedAt = runtime.completedCoreFrames
        try await waitForMacCoreTestCondition("The anaglyph recorder did not deliver canonical frames", timeout: .seconds(8)) {
            runtime.completedCoreFrames >= startedAt + 6 && runtime.video.frame?.softwareRaster == nil
        }
        var finished = false
        runtime.stopRecording { finished = true }
        try await waitForMacCoreTestCondition("The anaglyph recording did not finish", timeout: .seconds(8)) { finished }
        #expect(runtime.recordingError == nil)
        let asset = AVURLAsset(url: movie)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 400, height: 480))
        try await waitForMacCoreTestCondition(atlas, timeout: .seconds(8)) {
            runtime.video.frame?.softwareRaster?.anaglyph != nil
        }
    }

    @MainActor
    private func waitForSoftware3DSFrame(_ runtime: Runtime, topWidth: Int, lower: CGRect, stage: String,
                                         where matches: (RetroMedia.Raster) -> Bool) async throws {
        try await waitForMacCoreTestCondition("The software 3DS guest did not render \(stage)", timeout: .seconds(8)) {
            guard let frame = runtime.video.frame, frame.width == topWidth, frame.height == 480,
                  let screens = frame.softwareScreens,
                  screens.top == CGRect(x: 0, y: 0, width: topWidth, height: 240), screens.touch == lower,
                  // Copy the test probe directly to avoid populating the player's lazy bitmap.
                  let picture = frame.softwareRaster?.copyForCPU() else { return false }
            return matches(picture)
        }
    }

    private func pixel(_ raster: RetroMedia.Raster, x: Int, y: Int) -> SIMD3<UInt8> {
        let offset = y * raster.image.bytesPerRow + x * 4
        return SIMD3(raster.pixels[offset], raster.pixels[offset + 1], raster.pixels[offset + 2])
    }

    private func isTouchMarker(_ pixel: SIMD3<UInt8>) -> Bool {
        abs(Int(pixel.x) - 80) <= 3 && abs(Int(pixel.y) - 217) <= 3 && abs(Int(pixel.z) - 150) <= 3
    }

    @MainActor
    private func verifyPresentation(_ game: Game, width: Int, height: Int, paths: StudioPaths) async throws {
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 660),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: PlayerView(runtime: runtime, game: game, onClose: {}))
        window.contentView = host
        window.center()
        window.orderFrontRegardless()
        defer {
            runtime.terminate()
            window.close()
        }

        try await runtime.openInBackground(game)
        let session = try #require(runtime.snapshotSessionIdentity)
        let performance = try await waitForPresentation(runtime, in: host, stage: "initial playback")
        do {
            let frame = try #require(runtime.video.frame)
            #expect(frame.width == width && frame.height == height)
            #expect(frame.softwareRaster != nil)
            if game.platform == .ds {
                #expect(runtime.dsResolution == .native)
                let screens = try #require(frame.softwareScreens)
                #expect(screens.top == CGRect(x: 0, y: 0, width: 256, height: 192))
                #expect(screens.touch == CGRect(x: 0, y: 192, width: 256, height: 192))
                runtime.setTouch(CGPoint(x: 128, y: 96), size: screens.touch.size)
                runtime.setTouch(nil, size: .zero)
            } else {
                #expect(frame.softwareScreens == nil)
            }
            let report = performance.report(source: "mac-software-metal-test", targetFPS: nil)
            #expect(report.presentationCopies == 0)
            #expect(report.presentationBytes == 0)
            #expect(report.softwareTextureUploadBytes >= UInt64(width * height * 4))
        }

        runtime.togglePause()
        try #require(runtime.paused)
        try await waitForMacCoreTestCondition("The paused software core still had a frame in flight") {
            !runtime.hasContinuousFrameInFlight
        }
        let pausedAt = runtime.completedCoreFrames
        let sequence = try #require(runtime.videoSequence)
        let pausedFrame = try #require(runtime.video.frame)
        let screenshot = paths.data.appending(path: "\(game.platform.rawValue)-software.png")
        try await runtime.screenshot(to: screenshot, sessionID: session)
        let imageSource = try #require(CGImageSourceCreateWithURL(screenshot as CFURL, nil))
        let exported = try #require(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        #expect(exported.width == width && exported.height == height)
        #expect(runtime.video.frame === pausedFrame)
        #expect(runtime.completedCoreFrames == pausedAt)
        let copiesAfterScreenshot = performance.report(source: "mac-software-metal-test", targetFPS: nil).presentationCopies
        #expect(copiesAfterScreenshot == 1)

        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        let saving = Task { @MainActor in try await runtime.saveSnapshot(1) }
        try await waitForMacCoreTestCondition("The snapshot did not reach the paused core") {
            gate.isHoldingWorker && runtime.isSnapshotOperationInProgress
        }
        #expect(performance.report(source: "mac-software-metal-test", targetFPS: nil).presentationCopies == copiesAfterScreenshot)
        gate.release()
        try await saving.value
        let slot = paths.gameDirectory(game).appending(path: "Slot 1.state")
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: slot))
        let preview = try #require(snapshot.preview)
        let previewSource = try #require(CGImageSourceCreateWithData(preview as CFData, nil))
        let previewImage = try #require(CGImageSourceCreateImageAtIndex(previewSource, 0, nil))
        #expect(previewImage.width == width && previewImage.height == height)
        #expect(previewImage.dataProvider?.data.map { $0 as Data } == exported.dataProvider?.data.map { $0 as Data })
        #expect(runtime.video.frame === pausedFrame)
        #expect(runtime.completedCoreFrames == pausedAt)
        let copiesAfterSnapshot = performance.report(source: "mac-software-metal-test", targetFPS: nil).presentationCopies
        #expect(copiesAfterSnapshot == copiesAfterScreenshot + 1)

        // Copy from the lease without populating VideoFrame's lazy CPU bitmap before testing fallback.
        let pausedPixels = try #require(runtime.video.frame?.softwareRaster?.copyForCPU()).pixels
        let fallbackGate = MacCoreWorkerGate()
        defer { fallbackGate.release() }
        try await fallbackGate.waitUntilHeld()
        runtime.disableSoftwareMetalPresentation()
        #expect(!runtime.softwareMetalEnabled)
        #expect(runtime.videoSequence == sequence)
        #expect(runtime.completedCoreFrames == pausedAt)
        try await waitForMacCoreTestCondition("Preparing a retained picture waited for the paused core") {
            fallbackGate.isHoldingWorker && runtime.video.frame?.softwareRaster == nil
        }
        fallbackGate.release()
        do {
            let fallback = try #require(runtime.video.frame)
            #expect(fallback.softwareRaster == nil)
            #expect(fallback.pixels == pausedPixels)
            let image = try #require(fallback.full)
            #expect(image.dataProvider?.data.map { $0 as Data } == pausedPixels)
            #expect(performance.report(source: "mac-software-metal-test", targetFPS: nil).presentationCopies == copiesAfterSnapshot + 1)
        }
        try await waitForMacCoreTestCondition("The mounted player kept its Metal view after fallback") {
            !containsMetalView(host)
        }

        runtime.togglePause()
        try await waitForMacCoreTestCondition("The player did not continue in CoreGraphics") {
            guard let next = runtime.videoSequence, let frame = runtime.video.frame else { return false }
            return next > sequence && runtime.completedCoreFrames > pausedAt && frame.softwareRaster == nil
                && frame.full != nil && !containsMetalView(host)
        }
        #expect(performance.report(source: "mac-software-metal-test", targetFPS: nil).presentationCopies > 1)

        try await runtime.closeInBackground()
        try await runtime.openInBackground(game)
        #expect(runtime.snapshotSessionIdentity != session)
        let reopened = try await waitForPresentation(runtime, in: host, stage: "reopened playback")
        #expect(reopened !== performance)
        #expect(reopened.report(source: "mac-software-metal-test", targetFPS: nil).presentationCopies == 0)
        try await runtime.closeInBackground()
        #expect(runtime.snapshotSessionIdentity == nil)
    }

    @MainActor
    private func waitForPresentation(_ runtime: Runtime, in host: NSView, stage: String) async throws -> EmulationPerformance {
        try #require(runtime.softwareMetalEnabled, "The software Metal path was unavailable during \(stage).")
        let performance = try #require(runtime.video.performance)
        try await waitForMacCoreTestCondition("The mounted player did not present a Metal frame during \(stage)", timeout: .seconds(8)) {
            let report = performance.report(source: "mac-software-metal-test", targetFPS: nil)
            return runtime.softwareMetalEnabled && containsMetalView(host) && runtime.video.frame?.softwareRaster != nil
                && runtime.completedCoreFrames >= 30 && report.softwareMetalPresentations >= 6
                && report.softwareTextureUploadBytes > 0
        }
        return performance
    }

    @MainActor
    private func containsMetalView(_ view: NSView) -> Bool {
        metalView(in: view) != nil
    }

    @MainActor
    private func metalView(in view: NSView) -> MTKView? {
        if let metal = view as? MTKView { return metal }
        return view.subviews.lazy.compactMap { metalView(in: $0) }.first
    }
}
