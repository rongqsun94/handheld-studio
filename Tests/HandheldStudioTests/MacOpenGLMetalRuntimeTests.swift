import AppKit
import ImageIO
import MetalKit
import StudioCoreSupport
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import HandheldStudio

@Suite(.serialized)
struct MacOpenGLMetalRuntimeTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANDHELD_VERIFY_OPENGL_METAL"] == "1"))
    @MainActor
    func mountedHighResolutionDSUsesOpenGLMetalWithoutContinuousReadback() async throws {
        try #require(MetalGameDisplay.isAvailable, "The mounted test requires a supported Metal device.")
        try #require(EmulationPerformance.isConfigured, "Set HANDHELD_PERF_REPORT to collect frame counters.")
        let application = NSApplication.shared
        let wasProhibited = application.activationPolicy() == .prohibited
        if wasProhibited { try #require(application.setActivationPolicy(.accessory)) }
        defer { if wasProhibited { application.setActivationPolicy(.prohibited) } }

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "handheld-mac-ds-opengl-metal-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let quina = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/quina.nds")
        let game = try #require(try library.insert([quina]))

        for resolution in [DSResolution.double, .triple, .quadruple] {
            try library.setDSResolution(resolution, for: game)
            let configured = try #require(library.selection)
            try await verifyPresentation(configured, resolution: resolution, paths: paths)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANDHELD_VERIFY_OPENGL_METAL"] == "1"))
    @MainActor
    func mountedDoubleResolutionDSRestoresSnapshotsAndReturnsToMetalAfterGIF() async throws {
        try #require(MetalGameDisplay.isAvailable, "The mounted test requires a supported Metal device.")
        try #require(EmulationPerformance.isConfigured, "Set HANDHELD_PERF_REPORT to collect frame counters.")
        let application = NSApplication.shared
        let wasProhibited = application.activationPolicy() == .prohibited
        if wasProhibited { try #require(application.setActivationPolicy(.accessory)) }
        defer { if wasProhibited { application.setActivationPolicy(.prohibited) } }

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "handheld-mac-ds-opengl-capture-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let quina = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/quina.nds")
        let imported = try #require(try library.insert([quina]))
        try library.setDSResolution(.double, for: imported)
        let game = try #require(library.selection)
        let runtime = Runtime(paths: paths, threeDSPresentation: .automatic)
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

        let width = 512
        let height = 768
        let points = [(x: 42, y: 24), (x: 256, y: 162), (x: 422, y: 321),
                      (x: 64, y: 416), (x: 221, y: 588), (x: 444, y: 739)]
        try await runtime.openInBackground(game)
        let performance = try #require(runtime.video.performance)
        try await waitForMacCoreTestCondition("2× DS did not start with a visible shared OpenGL frame", timeout: .seconds(10)) {
            runtime.video.metalFrame?.isOpenGL == true && self.containsMetalView(host)
                && self.report(performance).sharedMetalPresentations >= 6 && runtime.completedCoreFrames >= 16
        }

        runtime.togglePause()
        try #require(runtime.paused)
        try await waitForMacCoreTestCondition("The DS did not settle before saving its paused frame") {
            !runtime.hasContinuousFrameInFlight
        }
        let beforeSave = await runtime.openGLReadbackCount()
        let frozenAt = runtime.completedCoreFrames
        let frozenSamples: [SIMD3<UInt8>]
        do {
            let frozen = try #require(runtime.video.metalFrame)
            try #require(frozen.isOpenGL && frozen.width == width && frozen.height == height)
            frozenSamples = try await textureSamples(frozen, at: points)
            try await runtime.saveSnapshot(1)
            #expect(runtime.video.metalFrame === frozen)
        }
        #expect(runtime.paused && runtime.completedCoreFrames == frozenAt)
        #expect(await runtime.openGLReadbackCount() == beforeSave)
        let preview = try #require(runtime.slots.first { $0.id == 1 }?.preview)
        let previewImage = try #require(preview.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(previewImage.width == width && previewImage.height == height)
        #expect(try imageSamples(previewImage, at: points) == frozenSamples)

        runtime.togglePause()
        try await waitForMacCoreTestCondition("The DS did not advance beyond the saved snapshot") {
            runtime.completedCoreFrames >= frozenAt + 6 && runtime.video.metalFrame?.isOpenGL == true
        }
        runtime.togglePause()
        try #require(runtime.paused)
        try await runtime.loadSnapshot(1)
        #expect(runtime.paused && runtime.directMetalEnabled && runtime.video.metalFrame == nil)
        let restored = try #require(runtime.video.frame?.full)
        #expect(restored.width == width && restored.height == height)
        #expect(try imageSamples(restored, at: points) == frozenSamples)
        #expect(await runtime.openGLReadbackCount() == beforeSave)

        let beforeResume = report(performance).sharedMetalPresentations
        runtime.togglePause()
        try await waitForMacCoreTestCondition("The DS did not return to mounted shared Metal after loading its snapshot") {
            runtime.video.metalFrame?.isOpenGL == true && self.containsMetalView(host)
                && self.report(performance).sharedMetalPresentations >= beforeResume + 3
        }
        let beforeCapture = await runtime.openGLReadbackCount()
        #expect(beforeCapture == beforeSave)
        let sessionID = try #require(runtime.snapshotSessionIdentity)
        let missingDestination = directory.appending(path: "missing/unwritable.gif")
        do {
            try await runtime.startGIFRecording(to: missingDestination, sessionID: sessionID)
            Issue.record("DS recording started without a writable staging parent")
        } catch GameplayCaptureIssue.stagingFailed(.gif, let destination, let cause) {
            #expect(destination == missingDestination)
            #expect((cause as NSError).domain == NSCocoaErrorDomain)
            #expect(runtime.recordingState == .idle)
            #expect(runtime.directMetalEnabled && runtime.video.metalFrame?.isOpenGL == true)
            #expect(!runtime.isGameTransitionInProgress)
        }
        let gif = directory.appending(path: "dual-screen.gif")
        try await runtime.startGIFRecording(to: gif, sessionID: sessionID)
        try #require(runtime.recordingFormat == .gif && runtime.recordingState == .recording)
        let capturedFrom = runtime.completedCoreFrames
        try await waitForMacCoreTestCondition("DS GIF capture did not drive the high-resolution CPU frame path", timeout: .seconds(5)) {
            runtime.recordingState == .recording && runtime.completedCoreFrames >= capturedFrom + 15
                && runtime.video.metalFrame == nil && runtime.video.frame?.width == width && runtime.video.frame?.height == height
        }
        let duringCapture = await runtime.openGLReadbackCount()
        #expect(duringCapture > beforeCapture)

        let beforeRecovery = report(performance).sharedMetalPresentations
        var finished = false
        runtime.stopRecording { finished = true }
        try await waitForMacCoreTestCondition("The DS GIF did not finish writing", timeout: .seconds(8)) { finished }
        #expect(runtime.recordingState == .idle)
        #expect(runtime.recordingError == nil)
        let clip = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        let type = try #require(CGImageSourceGetType(clip))
        #expect(type as String == UTType.gif.identifier)
        #expect(CGImageSourceGetStatus(clip) == .statusComplete)
        let frameCount = CGImageSourceGetCount(clip)
        try #require(frameCount >= 3)
        for index in [0, frameCount - 1] {
            let frame = try #require(CGImageSourceCreateImageAtIndex(clip, index, nil))
            #expect(frame.width == 320 && frame.height == 480)
        }

        try await waitForMacCoreTestCondition("The DS did not resume mounted shared Metal after GIF capture") {
            runtime.directMetalEnabled && runtime.video.metalFrame?.isOpenGL == true && self.containsMetalView(host)
                && self.report(performance).sharedMetalPresentations >= beforeRecovery + 3
        }
        let recoveredReadbacks = await runtime.openGLReadbackCount()
        let recoveredAt = runtime.completedCoreFrames
        let recoveredPresentations = report(performance).sharedMetalPresentations
        try await waitForMacCoreTestCondition("Shared Metal did not keep presenting after GIF capture") {
            runtime.video.metalFrame?.isOpenGL == true && runtime.completedCoreFrames >= recoveredAt + 12
                && self.report(performance).sharedMetalPresentations >= recoveredPresentations + 3
        }
        #expect(await runtime.openGLReadbackCount() == recoveredReadbacks)
    }

    @MainActor
    private func verifyPresentation(_ game: Game, resolution: DSResolution, paths: StudioPaths) async throws {
        let runtime = Runtime(paths: paths, threeDSPresentation: .automatic)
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
        try #require(runtime.directMetalEnabled, "DS \(resolution.title) could not enable shared Metal.")
        #expect(runtime.dsResolution == resolution)
        let performance = try #require(runtime.video.performance)
        let firstReadbacks = await runtime.openGLReadbackCount()
        let firstReport = report(performance)
        let firstCoreFrames = runtime.completedCoreFrames
        try await waitForMacCoreTestCondition("DS \(resolution.title) did not present OpenGL textures in the window",
                                             timeout: .seconds(10)) {
            runtime.directMetalEnabled && runtime.video.metalFrame?.isOpenGL == true
                && self.containsMetalView(host) && runtime.completedCoreFrames >= firstCoreFrames + 45
                && self.report(performance).sharedMetalPresentations >= firstReport.sharedMetalPresentations + 6
        }

        runtime.togglePause()
        try #require(runtime.paused)
        try await waitForMacCoreTestCondition("The paused DS still had a frame in flight") {
            !runtime.hasContinuousFrameInFlight
        }
        let stableReport = report(performance)
        #expect(await runtime.openGLReadbackCount() == firstReadbacks)
        #expect(stableReport.presentationCopies == firstReport.presentationCopies)
        #expect(stableReport.presentationBytes == firstReport.presentationBytes)
        #expect(stableReport.softwareTextureUploadBytes == 0)

        let scale = resolution.rawValue
        let width = 256 * scale
        let halfHeight = 192 * scale
        let frame = try #require(runtime.video.metalFrame)
        let sequence = frame.sequence
        let pausedAt = runtime.completedCoreFrames
        #expect(frame.isOpenGL)
        #expect(frame.width == width && frame.height == halfHeight * 2)
        let bounds = try #require(frame.screenBounds)
        #expect(bounds.top == CGRect(x: 0, y: 0, width: width, height: halfHeight))
        #expect(bounds.touch == CGRect(x: 0, y: halfHeight, width: width, height: halfHeight))

        let points = [12, 56, 98, 146, 178, 204, 248, 290, 338, 370].flatMap { y in
            [14, 56, 105, 151, 208, 240].map { x in
                (x: x * scale + scale / 2, y: y * scale + scale / 2)
            }
        }
        let displayed = try await textureSamples(frame, at: points)
        #expect(displayed.contains { $0 != .zero }, "Quina did not produce any visible sampled colors.")
        let screenshot = paths.data.appending(path: "DS-\(scale)x.png")
        let sessionID = try #require(runtime.snapshotSessionIdentity)
        try await runtime.screenshot(to: screenshot, sessionID: sessionID)
        let picture = try #require(SnapshotPreview.decode(Data(contentsOf: screenshot), maximumWidth: width,
                                                           maximumHeight: halfHeight * 2))
        #expect(picture.width == width && picture.height == halfHeight * 2)
        #expect(try imageSamples(picture, at: points) == displayed)
        #expect(runtime.video.metalFrame === frame)
        #expect(runtime.videoSequence == sequence)
        #expect(runtime.completedCoreFrames == pausedAt)
        #expect(report(performance).presentationCopies > stableReport.presentationCopies)

        runtime.disableDirectMetalPresentation()
        try await waitForMacCoreTestCondition("The paused DS did not switch from the shared texture to CoreGraphics") {
            !runtime.directMetalEnabled && runtime.video.metalFrame == nil && runtime.videoSequence == sequence
                && runtime.video.frame?.full != nil && !self.containsMetalView(host)
        }
        let fallback = try #require(runtime.video.frame)
        let top = try #require(fallback.top)
        let touch = try #require(fallback.touch)
        #expect(top.width == width && top.height == halfHeight)
        #expect(touch.width == width && touch.height == halfHeight)
        #expect(try imageSamples(#require(fallback.full), at: points) == displayed)
        #expect(runtime.completedCoreFrames == pausedAt)

        let fallbackReadbacks = await runtime.openGLReadbackCount()
        runtime.togglePause()
        try await waitForMacCoreTestCondition("The DS did not continue playing through CoreGraphics") {
            guard let next = runtime.videoSequence, let picture = runtime.video.frame else { return false }
            return next > sequence && runtime.completedCoreFrames > pausedAt && runtime.video.metalFrame == nil
                && picture.width == width && picture.height == halfHeight * 2 && !self.containsMetalView(host)
        }
        #expect(await runtime.openGLReadbackCount() > fallbackReadbacks)
    }

    private func report(_ performance: EmulationPerformance) -> EmulationPerformance.Report {
        performance.report(source: "mac-ds-opengl-metal-test", targetFPS: nil)
    }

    @MainActor
    private func containsMetalView(_ view: NSView) -> Bool {
        view is MTKView || view.subviews.contains { containsMetalView($0) }
    }

    @MainActor
    private func textureSamples(_ frame: MacMetalFrame, at points: [(x: Int, y: Int)]) async throws -> [SIMD3<UInt8>] {
        let device = frame.texture.device
        let queue = try #require(device.makeCommandQueue())
        let stride = 256
        let buffer = try #require(device.makeBuffer(length: stride * points.count, options: .storageModeShared))
        let command = try #require(queue.makeCommandBuffer())
        if let event = frame.readyEvent { command.encodeWaitForEvent(event, value: frame.readyValue) }
        let blit = try #require(command.makeBlitCommandEncoder())
        for (index, point) in points.enumerated() {
            let row = frame.bottomLeftOrigin ? frame.height - point.y - 1 : point.y
            blit.copy(from: frame.texture, sourceSlice: 0, sourceLevel: 0,
                      sourceOrigin: MTLOrigin(x: point.x, y: row, z: 0),
                      sourceSize: MTLSize(width: 1, height: 1, depth: 1), to: buffer,
                      destinationOffset: index * stride, destinationBytesPerRow: stride,
                      destinationBytesPerImage: stride)
        }
        blit.endEncoding()
        command.addCompletedHandler { _ in withExtendedLifetime(frame) {} }
        command.commit()
        try await waitForMacCoreTestCondition("The paused OpenGL texture could not be sampled in Metal") {
            command.status == .completed || command.status == .error
        }
        try #require(command.status == .completed)
        let pixels = buffer.contents().assumingMemoryBound(to: UInt8.self)
        let bgra = frame.texture.pixelFormat == .bgra8Unorm
        return points.indices.map { index in
            let offset = index * stride
            return SIMD3(pixels[offset + (bgra ? 2 : 0)], pixels[offset + 1], pixels[offset + (bgra ? 0 : 2)])
        }
    }

    private func imageSamples(_ image: CGImage, at points: [(x: Int, y: Int)]) throws -> [SIMD3<UInt8>] {
        var bytes = [UInt8](repeating: 0, count: points.count * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
            let context = try #require(CGContext(data: buffer.baseAddress, width: points.count, height: 1,
                                                 bitsPerComponent: 8, bytesPerRow: points.count * 4,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info))
            for (index, point) in points.enumerated() {
                let pixel = try #require(image.cropping(to: CGRect(x: point.x, y: point.y, width: 1, height: 1)))
                context.draw(pixel, in: CGRect(x: index, y: 0, width: 1, height: 1))
            }
        }
        return points.indices.map { index in
            let offset = index * 4
            return SIMD3(bytes[offset], bytes[offset + 1], bytes[offset + 2])
        }
    }
}
