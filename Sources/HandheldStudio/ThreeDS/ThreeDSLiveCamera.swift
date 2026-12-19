import Accelerate
import AVFoundation
import Combine
import CoreGraphics
import CoreVideo
import Foundation

struct ThreeDSCameraFrame {
    let pixels: Data
    let preview: CGImage

    init(pixelBuffer: CVPixelBuffer) throws {
        let width = ThreeDSCameraImage.width
        let height = ThreeDSCameraImage.height
        let stride = ThreeDSCameraImage.stride
        let error = StudioError("无法读取 Mac 相机画面。")
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { throw error }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let inputWidth = CVPixelBufferGetWidth(pixelBuffer)
        let inputHeight = CVPixelBufferGetHeight(pixelBuffer)
        let inputStride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let cropUnit = min(inputWidth / 4, inputHeight / 3)
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer), cropUnit > 0 else { throw error }
        let cropWidth = cropUnit * 4
        let cropHeight = cropUnit * 3
        let offset = (inputHeight - cropHeight) / 2 * inputStride + (inputWidth - cropWidth) / 2 * 4
        let flags = vImage_Flags(kvImageNoFlags)
        var input = vImage_Buffer(data: base.advanced(by: offset), height: vImagePixelCount(cropHeight),
                                  width: vImagePixelCount(cropWidth), rowBytes: inputStride)
        var pixels = Data(count: height * stride)
        let converted = pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            var output = vImage_Buffer(data: bytes.baseAddress, height: vImagePixelCount(height),
                                       width: vImagePixelCount(width), rowBytes: stride)
            let bgraToRGBA: [UInt8] = [2, 1, 0, 3]
            if cropWidth == width && cropHeight == height {
                return vImagePermuteChannels_ARGB8888(&input, &output, bgraToRGBA, flags)
            }
            let scaled = vImageScale_ARGB8888(&input, &output, nil, flags)
            guard scaled == kvImageNoError else { return scaled }
            var scaledInput = output
            return vImagePermuteChannels_ARGB8888(&scaledInput, &output, bgraToRGBA, flags)
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let format = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue))
        guard converted == kvImageNoError, let provider = CGDataProvider(data: pixels as CFData),
              let preview = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: stride, space: colorSpace, bitmapInfo: format, provider: provider,
                                    decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw error }
        self.pixels = pixels
        self.preview = preview
    }
}

@MainActor
final class ThreeDSCameraPreview: ObservableObject {
    @Published var image: CGImage?
}

protocol ThreeDSLiveCamera: AnyObject {
    @MainActor func start() async throws
    @MainActor func takeFrame() throws -> ThreeDSCameraFrame?
    @MainActor func stop()
}

final class MacThreeDSLiveCamera: NSObject, ThreeDSLiveCamera, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.handheld-studio.3ds-camera")
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private var observers: [NSObjectProtocol] = [] // Used on queue.
    private let lock = NSLock()
    private var stopped = false
    private var failure: StudioError?
    private var pending: ThreeDSCameraFrame?

    @MainActor
    func start() async throws {
        guard AVCaptureDevice.default(for: .video) != nil else { throw StudioError("Mac 上没有可用的相机。") }
        let authorized: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: authorized = true
        case .notDetermined: authorized = await AVCaptureDevice.requestAccess(for: .video)
        default: authorized = false
        }
        guard authorized else {
            throw StudioError("请在「系统设置 → 隐私与安全性 → 相机」中允许 Handheld Studio 使用相机。")
        }
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    try self.startCapture()
                    continuation.resume(returning: ())
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func startCapture() throws {
        guard !lock.withLock({ stopped }) else { throw CancellationError() }
        guard let device = AVCaptureDevice.default(for: .video) else { throw StudioError("Mac 上没有可用的相机。") }
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw StudioError("无法配置 Mac 相机。")
        }
        session.addInput(input)
        session.addOutput(output)
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        else if session.canSetSessionPreset(.medium) { session.sessionPreset = .medium }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        session.commitConfiguration()
        observers = [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.didStopRunningNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) { [weak self] _ in
                self?.fail(StudioError("Mac 相机已停止。可以在相机面板中重新开启。"))
            }
        }
        guard !lock.withLock({ stopped }) else { throw CancellationError() }
        session.startRunning()
        guard session.isRunning else { throw StudioError("无法启动 Mac 相机。请检查相机是否可用。") }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer), !lock.withLock({ stopped }) else { return }
        do {
            let frame = try ThreeDSCameraFrame(pixelBuffer: buffer)
            lock.withLock { if !stopped { pending = frame } }
        } catch { fail(StudioError("无法读取 Mac 相机画面。")) }
    }

    @MainActor
    func takeFrame() throws -> ThreeDSCameraFrame? {
        try lock.withLock {
            if let failure { throw failure }
            defer { pending = nil }
            return pending
        }
    }

    @MainActor
    func stop() {
        lock.withLock {
            stopped = true
            pending = nil
        }
        queue.async {
            self.observers.forEach { NotificationCenter.default.removeObserver($0) }
            self.observers.removeAll()
            self.output.setSampleBufferDelegate(nil, queue: nil)
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func fail(_ error: StudioError) {
        lock.withLock {
            if !stopped {
                failure = error
                pending = nil
            }
        }
    }
}
