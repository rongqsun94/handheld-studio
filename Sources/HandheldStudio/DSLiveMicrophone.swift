import AVFoundation
import AudioToolbox
import CoreMedia
import Foundation

protocol DSLiveMicrophone: AnyObject {
    @MainActor func start() async throws
    @MainActor func takeSamples() throws -> [Int16]
    @MainActor func stop()
}

final class MacDSLiveMicrophone: NSObject, DSLiveMicrophone, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.handheld-studio.ds-microphone")
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private let sampleRate: UInt32
    private let capacity: Int
    private var observers: [NSObjectProtocol] = [] // Used on queue.
    private let lock = NSLock()
    private var stopped = false
    private var failure: StudioError?
    private var pending: [Int16] = []

    init(sampleRate: UInt32) {
        self.sampleRate = sampleRate
        capacity = Int(sampleRate) / 4
    }

    @MainActor
    func start() async throws {
        guard AVCaptureDevice.default(for: .audio) != nil else { throw StudioError("Mac 上没有可用的麦克风。") }
        let authorized: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: authorized = true
        case .notDetermined: authorized = await AVCaptureDevice.requestAccess(for: .audio)
        default: authorized = false
        }
        guard authorized else {
            throw StudioError("请在「系统设置 → 隐私与安全性 → 麦克风」中允许 Handheld Studio 使用麦克风。")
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
        guard let device = AVCaptureDevice.default(for: .audio) else { throw StudioError("Mac 上没有可用的麦克风。") }
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw StudioError("无法配置 Mac 麦克风。")
        }
        session.addInput(input)
        session.addOutput(output)
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Double(sampleRate), AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        session.commitConfiguration()
        observers = [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.didStopRunningNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) { [weak self] _ in
                self?.fail(StudioError("Mac 麦克风已停止。可以从 DS 麦克风菜单重新开启。"))
            }
        }
        guard !lock.withLock({ stopped }) else { throw CancellationError() }
        session.startRunning()
        guard session.isRunning else { throw StudioError("无法启动 Mac 麦克风。请检查输入设备。") }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0, CMSampleBufferDataIsReady(sampleBuffer), !lock.withLock({ stopped }) else { return }
        let error = StudioError("无法读取 Mac 麦克风的音频格式。")
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              format.mFormatID == kAudioFormatLinearPCM, format.mChannelsPerFrame == 1,
              format.mBytesPerFrame == 2, format.mBitsPerChannel == 16,
              format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0,
              format.mFormatFlags & (kAudioFormatFlagIsFloat | kAudioFormatFlagIsBigEndian) == 0,
              abs(format.mSampleRate - Double(sampleRate)) < 0.5,
              let block = CMSampleBufferGetDataBuffer(sampleBuffer),
              frames <= CMBlockBufferGetDataLength(block) / MemoryLayout<Int16>.stride else {
            fail(error)
            return
        }
        let count = min(frames, capacity)
        let offset = (frames - count) * MemoryLayout<Int16>.stride
        var samples = [Int16](repeating: 0, count: count)
        let result = samples.withUnsafeMutableBytes { bytes -> OSStatus? in
            guard let destination = bytes.baseAddress else { return nil }
            return CMBlockBufferCopyDataBytes(block, atOffset: offset, dataLength: bytes.count, destination: destination)
        }
        guard result == noErr else { fail(error); return }
        lock.withLock {
            guard !stopped else { return }
            let discard = pending.count + samples.count - capacity
            if discard > 0 { pending.removeFirst(discard) }
            pending.append(contentsOf: samples)
        }
    }

    @MainActor
    func takeSamples() throws -> [Int16] {
        try lock.withLock {
            if let failure { throw failure }
            defer { pending = [] }
            return pending
        }
    }

    @MainActor
    func stop() {
        lock.withLock {
            stopped = true
            pending = []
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
                pending = []
            }
        }
    }
}
