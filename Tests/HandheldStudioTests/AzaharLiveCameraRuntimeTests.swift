import CoreGraphics
import CoreVideo
import Foundation
import ModernPlatforms
import Testing
@testable import HandheldStudio

private let project = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
private let cameraROM = project.appending(path: ".build/azahar-camera-fixture/camera.3dsx")
private let qrFrames = project.appending(path: ".build/camera-reference", directoryHint: .isDirectory)
private let cameraFixturesReady = [cameraROM, qrFrames.appending(path: "Camera-QR-A.ppm"),
                                   qrFrames.appending(path: "Camera-QR-B.ppm"),
                                   qrFrames.appending(path: "Camera-QR-A.png")]
    .allSatisfy { FileManager.default.isReadableFile(atPath: $0.path) }

@MainActor
private final class ScriptedLive3DSCamera: ThreeDSLiveCamera {
    var frame: ThreeDSCameraFrame?
    var frameError: StudioError?
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var reads = 0

    func start() async throws {
        starts += 1
    }

    func takeFrame() throws -> ThreeDSCameraFrame? {
        reads += 1
        if let frameError { throw frameError }
        let latest = frame
        frame = nil
        return latest
    }

    func stop() {
        stops += 1
    }
}

@MainActor
private final class DelayedLive3DSCamera: ThreeDSLiveCamera {
    var startContinuation: CheckedContinuation<Void, Never>?
    private(set) var stops = 0
    private(set) var reads = 0

    func start() async throws {
        await withCheckedContinuation { startContinuation = $0 }
    }

    func takeFrame() throws -> ThreeDSCameraFrame? {
        reads += 1
        return nil
    }

    func stop() {
        stops += 1
    }

    func finishStarting() {
        startContinuation?.resume()
        startContinuation = nil
    }
}

extension RuntimeTests {
    @Test(.enabled(if: cameraFixturesReady))
    @MainActor
    func threeDSLiveCameraDeliversLatestFrameAndClearsSoftwareSession() async throws {
        try await verifyLive3DSCamera(resolution: .native, evidence: "Software")
    }

    @Test(.enabled(if: cameraFixturesReady && StudioPaths().threeDSVulkanRenderer() != nil))
    @MainActor
    func threeDSLiveCameraDeliversLatestFrameAndClearsVulkanSession() async throws {
        try await verifyLive3DSCamera(resolution: .double, evidence: "Vulkan")
    }

    @Test(.enabled(if: verifiesSharedMetal && cameraFixturesReady && StudioPaths().threeDSVulkanRenderer() != nil))
    @MainActor
    func threeDSLiveCameraKeepsDeliveringSharedMetalFrames() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Handheld3DSLiveCameraMetal-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let imported = try #require(try library.insert([cameraROM]))
        try library.setThreeDSResolution(.double, for: imported)
        let game = try #require(library.selection)
        let runtime = Runtime(paths: paths, threeDSPresentation: .automatic)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        #expect(runtime.threeDSResolution == .double)
        try await waitForMacCoreTestCondition("The Vulkan camera guest did not start delivering shared Metal frames",
                                              timeout: .seconds(5)) {
            runtime.video.metalFrame != nil
        }

        let source = ScriptedLive3DSCamera()
        let frame = try ThreeDSCameraFrame(pixelBuffer: makePaddedCameraBGRA("A"))
        let sessionID = try #require(runtime.snapshotSessionIdentity)
        try await runtime.startThreeDSLiveCamera(source, sessionID: sessionID)
        source.frame = frame
        try await waitForMacCoreTestCondition("The live camera did not accept the host image") {
            runtime.threeDSCameraPreview.image === frame.preview
        }
        let acceptedAt = runtime.videoSequence ?? 0
        try await waitForMacCoreTestCondition("The live camera stopped delivering fresh shared Metal frames",
                                              timeout: .seconds(5)) {
            runtime.threeDSLiveCameraActive && (runtime.video.metalFrame?.sequence ?? 0) > acceptedAt
        }
    }

    @Test(.enabled(if: cameraFixturesReady))
    @MainActor
    func threeDSLiveCameraFailureAndLateStartCannotKeepAnOldFrame() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Handheld3DSLiveCameraFailure-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([cameraROM]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        try await waitForCameraGuest(runtime, .blank)

        let sessionID = try #require(runtime.snapshotSessionIdentity)
        let source = ScriptedLive3DSCamera()
        try await runtime.startThreeDSLiveCamera(source, sessionID: sessionID)
        source.frame = try ThreeDSCameraFrame(pixelBuffer: makePaddedCameraBGRA("A"))
        try await waitForCameraGuest(runtime, .alpha)
        #expect(runtime.threeDSCameraPreview.image != nil)
        source.frameError = StudioError("Synthetic Mac camera disconnected.")
        try await waitForCameraGuest(runtime, .blank)
        #expect(source.stops == 1)
        #expect(runtime.threeDSLiveCameraError == source.frameError?.localizedDescription)
        #expect(runtime.threeDSCameraPreview.image == nil)
        #expect(!runtime.threeDSLiveCameraActive)

        let delayedSource = DelayedLive3DSCamera()
        let startup = Task { @MainActor in try await runtime.startThreeDSLiveCamera(delayedSource, sessionID: sessionID) }
        for _ in 0..<20 {
            if delayedSource.startContinuation != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        defer { delayedSource.finishStarting() }
        _ = try #require(delayedSource.startContinuation)
        #expect(runtime.threeDSLiveCameraStarting)
        try await runtime.closeInBackground()
        delayedSource.finishStarting()
        try await startup.value
        #expect(delayedSource.stops == 1)
        #expect(!runtime.threeDSLiveCameraStarting)
        #expect(!runtime.threeDSLiveCameraActive)
        try await runtime.openInBackground(game)
        await #expect(throws: CancellationError.self) {
            try await runtime.stopThreeDSLiveCameraInBackground(sessionID: sessionID)
        }
        await #expect(throws: CancellationError.self) {
            try await runtime.startThreeDSLiveCamera(sessionID: sessionID)
        }
        try await waitForCameraGuest(runtime, .blank)
        #expect(delayedSource.reads == 0)
        print("PASS Software: source failure cleared the guest and a start completed after session close did not reactivate")
    }

    @Test(.enabled(if: cameraFixturesReady))
    @MainActor
    func threeDSCameraStillAndClearYieldWhileCoreIsBusy() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Handheld3DSStillWorker-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([cameraROM]))
        let runtime = Runtime(paths: paths, threeDSPresentation: .raster)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        try await waitForCameraGuest(runtime, .blank)
        let sessionID = try #require(runtime.snapshotSessionIdentity)
        let url = qrFrames.appending(path: "Camera-QR-A.png")

        try await runCameraCommandBehindCoreGate(whileWaiting: { runtime.threeDSCameraImage == nil }) {
            try await runtime.setThreeDSCameraImageInBackground(sessionID: sessionID) {
                guard !Thread.isMainThread else { throw StudioError("Still camera used the main thread to prepare an image.") }
                return try ThreeDSCameraImage.read(url).framed(.closer)
            }
        }
        let rendered = try #require(runtime.threeDSCameraImage)
        #expect(rendered.framing == .closer)
        // The enlarged picture uses the normal framing path. Restore the framing the guest QR fixture expects.
        try await runtime.setThreeDSCameraImageInBackground(sessionID: sessionID) { try rendered.framed(.fit) }
        try await waitForCameraGuest(runtime, .alpha)

        try await runCameraCommandBehindCoreGate(whileWaiting: { runtime.threeDSCameraImage != nil }) {
            try await runtime.setThreeDSCameraImageInBackground(sessionID: sessionID) { nil }
        }
        #expect(runtime.threeDSCameraImage == nil)
        try await waitForCameraGuest(runtime, .blank)
    }

    @Test(.enabled(if: cameraFixturesReady))
    @MainActor
    func threeDSCameraStopSupersedesQueuedStartAndRestoresStill() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Handheld3DSCameraStartStop-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([cameraROM]))
        let runtime = Runtime(paths: paths, threeDSPresentation: .raster)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        let sessionID = try #require(runtime.snapshotSessionIdentity)
        let url = qrFrames.appending(path: "Camera-QR-A.png")
        try await runtime.setThreeDSCameraImageInBackground(sessionID: sessionID) { try ThreeDSCameraImage.read(url) }
        try await waitForCameraGuest(runtime, .alpha)

        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        let probe = MainRunLoopProbe()
        defer { probe.stop() }
        let startingSource = ScriptedLive3DSCamera()
        let starting = Task { @MainActor in try await runtime.startThreeDSLiveCamera(startingSource, sessionID: sessionID) }
        do {
            try await waitForMacCoreTestCondition("Live camera startup blocked the main run loop while waiting for the guest") {
                gate.isHoldingWorker && runtime.threeDSLiveCameraStarting && startingSource.starts == 1 && probe.ticks >= 4
            }
        } catch {
            gate.release()
            _ = await starting.result
            throw error
        }
        let stopping = Task { @MainActor in try await runtime.stopThreeDSLiveCameraInBackground(sessionID: sessionID) }
        do {
            try await waitForMacCoreTestCondition("A later camera stop did not cancel startup while the guest was busy") {
                gate.isHoldingWorker && !runtime.threeDSLiveCameraStarting && startingSource.stops == 1
            }
        } catch {
            gate.release()
            _ = await starting.result
            _ = await stopping.result
            throw error
        }
        gate.release()
        try await starting.value
        try await stopping.value
        #expect(!runtime.threeDSLiveCameraActive)
        #expect(startingSource.reads == 0)
        #expect(runtime.threeDSCameraImage?.name == url.lastPathComponent)
        try await waitForCameraGuest(runtime, .alpha)

        let nextSource = ScriptedLive3DSCamera()
        try await runtime.startThreeDSLiveCamera(nextSource, sessionID: sessionID)
        nextSource.frame = try ThreeDSCameraFrame(pixelBuffer: makePaddedCameraBGRA("B", wide: true))
        try await waitForCameraGuest(runtime, .beta)
    }

    @Test(.enabled(if: cameraFixturesReady))
    @MainActor
    func threeDSCameraAcceptedStillDoesNotStopNewerLiveStart() async throws {
        let controller = ThreeDSCameraController()
        let gate = CameraGuestWriteGate()
        defer { gate.release() }
        let url = qrFrames.appending(path: "Camera-QR-A.png")
        let still = Task { @MainActor in
            try await controller.setImageInBackground(prepare: { try ThreeDSCameraImage.read(url) }, sessionIsCurrent: { true }) {
                _, _, _ in await gate.hold()
            }
        }
        try await waitForMacCoreTestCondition("The still image did not reach the previously accepted guest write") { gate.isHeld }

        let source = ScriptedLive3DSCamera()
        let live = Task { @MainActor in
            try await controller.start(source, sessionIsCurrent: { true }) { _, _, _ in }
        }
        try await waitForMacCoreTestCondition("The newer camera did not start while the still write was pending") {
            controller.isStarting && source.starts == 1
        }
        gate.release()
        try await still.value
        try await live.value
        #expect(controller.isActive)
        #expect(controller.image == nil)
        #expect(source.stops == 0)
        controller.reset()
    }

    @Test(.enabled(if: cameraFixturesReady))
    @MainActor
    func threeDSCameraRetiredImagePreparationDoesNotReportOrWriteToNewGame() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Handheld3DSCameraRetired-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([cameraROM]))
        let runtime = Runtime(paths: paths, threeDSPresentation: .raster)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        let sessionID = try #require(runtime.snapshotSessionIdentity)
        let preparation = DelayedStillPreparation()
        defer { preparation.release() }
        let pending = Task { @MainActor in
            try await runtime.setThreeDSCameraImageInBackground(sessionID: sessionID) { try preparation.failAfterRelease() }
        }
        do {
            try await waitForMacCoreTestCondition("The detached image preparation did not start") { preparation.isWaiting }
            try await runtime.closeInBackground()
            try await runtime.openInBackground(game)
        } catch {
            preparation.release()
            _ = await pending.result
            throw error
        }
        #expect(runtime.snapshotSessionIdentity != sessionID)
        preparation.release()
        await #expect(throws: CancellationError.self) { try await pending.value }
        #expect(runtime.threeDSCameraImage == nil)
        try await waitForCameraGuest(runtime, .blank)
    }

    @MainActor
    private func verifyLive3DSCamera(resolution: AzaharVulkanResolution, evidence: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Handheld3DSLiveCamera-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let imported = try #require(try library.insert([cameraROM]))
        try library.setThreeDSResolution(resolution, for: imported)
        let game = try #require(library.selection)
        let runtime = Runtime(paths: paths, threeDSPresentation: .raster)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        #expect(runtime.threeDSResolution == resolution)
        let sessionID = try #require(runtime.snapshotSessionIdentity)
        try await waitForCameraGuest(runtime, .blank)
        #expect(runtime.video.metalFrame == nil)

        let alpha = try ThreeDSCameraFrame(pixelBuffer: makePaddedCameraBGRA("A"))
        let beta = try ThreeDSCameraFrame(pixelBuffer: makePaddedCameraBGRA("B", wide: true))
        let source = ScriptedLive3DSCamera()
        try await runtime.startThreeDSLiveCamera(source, sessionID: sessionID)
        #expect(runtime.threeDSLiveCameraActive)
        #expect(source.starts == 1)
        source.frame = alpha
        try await waitForCameraGuest(runtime, .alpha)
        try await waitForLiveCameraCorners(runtime, .alpha)
        try await saveLiveCameraSnapshot(runtime, renderer: evidence, stage: "Alpha")

        let frozenFrames: UInt64
        do {
            let gate = MacCoreWorkerGate()
            defer { gate.release() }
            try await gate.waitUntilHeld()
            source.frame = alpha
            source.frame = beta
            let probe = MainRunLoopProbe()
            defer { probe.stop() }
            try await waitForMacCoreTestCondition("The live 3DS camera did not queue a frame while the main run loop kept ticking") {
                gate.isHoldingWorker && runtime.hasPendingPeripheralFrame && probe.ticks >= 2
            }
            frozenFrames = runtime.completedCoreFrames
            let frozenPicture = try #require(runtime.video.frame?.full)
            let ticksBefore = probe.ticks
            try await waitForMacCoreTestCondition("The main run loop stalled behind a live 3DS camera frame",
                                                  timeout: .milliseconds(500)) {
                gate.isHoldingWorker && probe.ticks >= ticksBefore + 4
            }
            #expect(runtime.hasPendingPeripheralFrame)
            #expect(runtime.completedCoreFrames == frozenFrames)
            #expect(runtime.video.frame?.full === frozenPicture)
        }
        try await waitForCameraGuest(runtime, .beta)
        #expect(runtime.completedCoreFrames > frozenFrames)
        try await waitForLiveCameraCorners(runtime, .beta)
        try await saveLiveCameraSnapshot(runtime, renderer: evidence, stage: "Beta")
        #expect(source.reads > 0)

        runtime.togglePause()
        try await waitForMacCoreTestCondition("An accepted camera frame did not settle after pausing") {
            !runtime.hasPendingPeripheralFrame
        }
        let pausedAt = runtime.completedCoreFrames
        let pausedPicture = try #require(runtime.video.frame?.full)
        source.frame = alpha
        try await waitForMacCoreTestCondition("The paused camera did not accept a fresh host image") {
            runtime.threeDSCameraPreview.image === alpha.preview
        }
        #expect(runtime.paused)
        #expect(runtime.threeDSLiveCameraActive)
        #expect(runtime.completedCoreFrames == pausedAt)
        #expect(runtime.video.frame?.full === pausedPicture)
        runtime.togglePause()
        try await waitForCameraGuest(runtime, .alpha)

        try await runtime.stopThreeDSLiveCameraInBackground(sessionID: sessionID)
        #expect(!runtime.threeDSLiveCameraActive)
        #expect(source.stops == 1)
        try await waitForCameraGuest(runtime, .blank)
        try await saveLiveCameraSnapshot(runtime, renderer: evidence, stage: "Cleared")
        let readsAfterStop = source.reads
        source.frame = alpha
        try await Task.sleep(for: .milliseconds(150))
        #expect(source.reads == readsAfterStop)
        try await waitForCameraGuest(runtime, .blank)

        let secondSource = ScriptedLive3DSCamera()
        try await runtime.startThreeDSLiveCamera(secondSource, sessionID: sessionID)
        secondSource.frame = beta
        try await waitForCameraGuest(runtime, .beta)
        let stillURL = qrFrames.appending(path: "Camera-QR-A.png")
        try await runtime.setThreeDSCameraImageInBackground(sessionID: sessionID) { try ThreeDSCameraImage.read(stillURL) }
        #expect(!runtime.threeDSLiveCameraActive)
        #expect(secondSource.stops == 1)
        try await waitForCameraGuest(runtime, .alpha)
        try await saveLiveCameraSnapshot(runtime, renderer: evidence, stage: "Still-Replacement")
        let readsAfterStill = secondSource.reads
        secondSource.frame = beta
        try await Task.sleep(for: .milliseconds(150))
        #expect(secondSource.reads == readsAfterStill)
        try await waitForCameraGuest(runtime, .alpha)

        let finalSource = ScriptedLive3DSCamera()
        try await runtime.startThreeDSLiveCamera(finalSource, sessionID: sessionID)
        finalSource.frame = beta
        try await waitForCameraGuest(runtime, .beta)
        if resolution == .native { runtime.terminate() }
        else { try await runtime.closeInBackground() }
        #expect(runtime.game == nil)
        #expect(finalSource.stops == 1)
        #expect(!runtime.threeDSLiveCameraActive)
        finalSource.frame = alpha
        try await runtime.openInBackground(game)
        try await waitForCameraGuest(runtime, .blank)
        try await saveLiveCameraSnapshot(runtime, renderer: evidence, stage: "Fresh-Session")
        print("PASS \(evidence): live BGRA frames decoded Alpha and Beta in the 3DS guest, stopped, switched to still, and reopened blank")
    }
}

private final class DelayedStillPreparation: @unchecked Sendable {
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private var waiting = false

    var isWaiting: Bool { lock.withLock { waiting } }

    func failAfterRelease() throws -> ThreeDSCameraImage? {
        lock.withLock { waiting = true }
        _ = ready.wait(timeout: .now() + .seconds(5))
        throw StudioError("Synthetic still camera decode failure.")
    }

    func release() { ready.signal() }
}

@MainActor
private final class CameraGuestWriteGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    var isHeld: Bool { continuation != nil }

    func hold() async {
        guard !released else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private func runCameraCommandBehindCoreGate(whileWaiting: () -> Bool, action: @escaping @MainActor () async throws -> Void) async throws {
    let gate = MacCoreWorkerGate()
    defer { gate.release() }
    try await gate.waitUntilHeld()
    let probe = MainRunLoopProbe()
    defer { probe.stop() }
    var finished = false
    let command = Task { @MainActor in
        defer { finished = true }
        try await action()
    }
    do {
        try await waitForMacCoreTestCondition("A pending camera write blocked the main run loop or published early") {
            gate.isHoldingWorker && probe.ticks >= 4 && !finished && whileWaiting()
        }
    } catch {
        gate.release()
        _ = await command.result
        throw error
    }
    gate.release()
    try await command.value
}

private enum GuestCameraStatus: String {
    case blank, alpha, beta
}

@MainActor
private func cameraGuestPixel(_ runtime: Runtime, x: Int, y: Int, matches expected: [Int]) -> Bool {
    guard let image = runtime.video.frame?.full,
          let data = image.dataProvider?.data else { return false }
    let scale = image.height / 480
    let bytes = data as Data
    guard scale >= 1 else { return false }
    let row = (240 + y) * scale
    let column = (image.width - 320 * scale) / 2 + x * scale
    let index = row * image.bytesPerRow + column * 4
    guard index >= 0, index + 2 < bytes.count else { return false }
    return expected.enumerated().allSatisfy { abs($0.element - Int(bytes[index + $0.offset])) <= 9 }
}

@MainActor
private func cameraGuestStatus(_ runtime: Runtime) -> GuestCameraStatus? {
    if cameraGuestPixel(runtime, x: 5, y: 5, matches: [105, 105, 105]) { return .blank }
    if cameraGuestPixel(runtime, x: 5, y: 5, matches: [30, 220, 80]) { return .alpha }
    if cameraGuestPixel(runtime, x: 5, y: 5, matches: [40, 130, 230]) { return .beta }
    return nil
}

@MainActor
private func waitForLiveCameraCorners(_ runtime: Runtime, _ frame: GuestCameraStatus) async throws {
    let topLeft = frame == .alpha ? [232, 32, 32] : [32, 216, 32]
    let bottomRight = frame == .alpha ? [232, 200, 32] : [232, 32, 32]
    for _ in 0..<12 {
        if cameraGuestPixel(runtime, x: 20, y: 20, matches: topLeft),
           cameraGuestPixel(runtime, x: 300, y: 220, matches: bottomRight) { return }
        try await Task.sleep(for: .milliseconds(80))
    }
    throw StudioError("The 3DS guest did not receive the expected live BGRA frame color and orientation.")
}

@MainActor
private func waitForCameraGuest(_ runtime: Runtime, _ expected: GuestCameraStatus) async throws {
    for _ in 0..<65 {
        if cameraGuestStatus(runtime) == expected { return }
        try await Task.sleep(for: .milliseconds(80))
    }
    throw StudioError("Guest camera did not report \(expected.rawValue); last guest state \(cameraGuestStatus(runtime)?.rawValue ?? "unavailable").")
}

@MainActor
private func saveLiveCameraSnapshot(_ runtime: Runtime, renderer: String, stage: String) async throws {
    guard let path = ProcessInfo.processInfo.environment["HANDHELD_CAMERA_PROOF_OUTPUT"], !path.isEmpty else { return }
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "Handheld-3DS-Live-Camera-\(renderer)-\(stage).png")
    try await runtime.screenshot(to: url, sessionID: #require(runtime.snapshotSessionIdentity))
}

private func makePaddedCameraBGRA(_ label: String, wide: Bool = false) throws -> CVPixelBuffer {
    let sourceWidth = 640, sourceHeight = 480
    let width = wide ? 1280 : sourceWidth
    let height = wide ? 720 : sourceHeight
    let imageWidth = height * 4 / 3
    let imageLeft = (width - imageWidth) / 2
    let stride = width * 4 + 64
    let header = Data("P6\n\(sourceWidth) \(sourceHeight)\n255\n".utf8)
    let original = try Data(contentsOf: qrFrames.appending(path: "Camera-QR-\(label).ppm"))
    guard original.starts(with: header), original.count == header.count + sourceWidth * sourceHeight * 3 else {
        throw StudioError("The synthetic camera fixture has unexpected dimensions.")
    }
    let storage = UnsafeMutableRawPointer.allocate(byteCount: stride * height, alignment: 64)
    let bgra = storage.initializeMemory(as: UInt8.self, repeating: 0x65, count: stride * height)
    original.withUnsafeBytes { raw in
        let source = raw.bindMemory(to: UInt8.self)
        for y in 0..<height {
            let sourceY = y * sourceHeight / height
            for x in 0..<imageWidth {
                let sourceX = x * sourceWidth / imageWidth
                let rgb = header.count + (sourceY * sourceWidth + sourceX) * 3
                let target = y * stride + (imageLeft + x) * 4
                bgra[target] = source[rgb + 2]
                bgra[target + 1] = source[rgb + 1]
                bgra[target + 2] = source[rgb]
                bgra[target + 3] = 255
            }
        }
    }
    var buffer: CVPixelBuffer?
    let status = CVPixelBufferCreateWithBytes(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                               storage, stride, { _, address in
        if let address { UnsafeMutableRawPointer(mutating: address).deallocate() }
    }, nil, nil, &buffer)
    guard status == kCVReturnSuccess, let buffer else {
        storage.deallocate()
        throw StudioError("Could not create a controlled BGRA camera frame: \(status).")
    }
    return buffer
}
