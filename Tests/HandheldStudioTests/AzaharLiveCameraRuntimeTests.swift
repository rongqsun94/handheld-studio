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
        defer { try? runtime.close() }
        try runtime.open(game)
        try await waitForCameraGuest(runtime, .blank)

        let source = ScriptedLive3DSCamera()
        try await runtime.startThreeDSLiveCamera(source)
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
        let startup = Task { @MainActor in try await runtime.startThreeDSLiveCamera(delayedSource) }
        for _ in 0..<20 {
            if delayedSource.startContinuation != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        defer { delayedSource.finishStarting() }
        _ = try #require(delayedSource.startContinuation)
        #expect(runtime.threeDSLiveCameraStarting)
        try runtime.close()
        delayedSource.finishStarting()
        try await startup.value
        #expect(delayedSource.stops == 1)
        #expect(!runtime.threeDSLiveCameraStarting)
        #expect(!runtime.threeDSLiveCameraActive)
        try runtime.open(game)
        try await waitForCameraGuest(runtime, .blank)
        #expect(delayedSource.reads == 0)
        print("PASS Software: source failure cleared the guest and a start completed after session close did not reactivate")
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
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { try? runtime.close() }
        try runtime.open(game)
        #expect(runtime.threeDSResolution == resolution)
        try await waitForCameraGuest(runtime, .blank)

        let alpha = try ThreeDSCameraFrame(pixelBuffer: makePaddedCameraBGRA("A"))
        let beta = try ThreeDSCameraFrame(pixelBuffer: makePaddedCameraBGRA("B", wide: true))
        let source = ScriptedLive3DSCamera()
        try await runtime.startThreeDSLiveCamera(source)
        #expect(runtime.threeDSLiveCameraActive)
        #expect(source.starts == 1)
        source.frame = alpha
        try await waitForCameraGuest(runtime, .alpha)
        try await waitForLiveCameraCorners(runtime, .alpha)
        try saveLiveCameraSnapshot(runtime, renderer: evidence, stage: "Alpha")

        source.frame = alpha
        source.frame = beta
        try await waitForCameraGuest(runtime, .beta)
        try await waitForLiveCameraCorners(runtime, .beta)
        try saveLiveCameraSnapshot(runtime, renderer: evidence, stage: "Beta")
        #expect(source.reads > 0)

        try runtime.stopThreeDSLiveCamera()
        #expect(!runtime.threeDSLiveCameraActive)
        #expect(source.stops == 1)
        try await waitForCameraGuest(runtime, .blank)
        try saveLiveCameraSnapshot(runtime, renderer: evidence, stage: "Cleared")
        let readsAfterStop = source.reads
        source.frame = alpha
        try await Task.sleep(for: .milliseconds(150))
        #expect(source.reads == readsAfterStop)
        try await waitForCameraGuest(runtime, .blank)

        let secondSource = ScriptedLive3DSCamera()
        try await runtime.startThreeDSLiveCamera(secondSource)
        secondSource.frame = beta
        try await waitForCameraGuest(runtime, .beta)
        let still = try ThreeDSCameraImage.read(qrFrames.appending(path: "Camera-QR-A.png"))
        try runtime.setThreeDSCameraImage(still)
        #expect(!runtime.threeDSLiveCameraActive)
        #expect(secondSource.stops == 1)
        try await waitForCameraGuest(runtime, .alpha)
        try saveLiveCameraSnapshot(runtime, renderer: evidence, stage: "Still-Replacement")
        let readsAfterStill = secondSource.reads
        secondSource.frame = beta
        try await Task.sleep(for: .milliseconds(150))
        #expect(secondSource.reads == readsAfterStill)
        try await waitForCameraGuest(runtime, .alpha)

        let finalSource = ScriptedLive3DSCamera()
        try await runtime.startThreeDSLiveCamera(finalSource)
        finalSource.frame = beta
        try await waitForCameraGuest(runtime, .beta)
        try runtime.close()
        #expect(finalSource.stops == 1)
        #expect(!runtime.threeDSLiveCameraActive)
        finalSource.frame = alpha
        try runtime.open(game)
        try await waitForCameraGuest(runtime, .blank)
        try saveLiveCameraSnapshot(runtime, renderer: evidence, stage: "Fresh-Session")
        print("PASS \(evidence): live BGRA frames decoded Alpha and Beta in the 3DS guest, stopped, switched to still, and reopened blank")
    }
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
private func saveLiveCameraSnapshot(_ runtime: Runtime, renderer: String, stage: String) throws {
    guard let path = ProcessInfo.processInfo.environment["HANDHELD_CAMERA_PROOF_OUTPUT"], !path.isEmpty else { return }
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try runtime.screenshot(to: directory.appending(path: "Handheld-3DS-Live-Camera-\(renderer)-\(stage).png"))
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
