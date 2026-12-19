import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Darwin
import Foundation

/// Receives the raw presentation canvas and stereo PCM at the emulator's normal frame rate.
/// Initialization completes before handoff. The writer queue and submission lock own subsequent mutation.
final class GameplayRecorder: @unchecked Sendable {
    private let destination: URL
    private let stagingFolder: URL
    private let staging: URL
    private let scopedAccess: Bool
    private var ownsStagingOutput = false
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let pixels: AVAssetWriterInputPixelBufferAdaptor
    private let audioInput: AVAssetWriterInput?
    private let audioFormat: CMAudioFormatDescription?
    private let audioRate: CMTimeScale
    private let fps: Double
    private let canvas: CGRect
    private let pendingLimit: Int
    private let colors = CGColorSpaceCreateDeviceRGB()

    private let queue = DispatchQueue(label: "app.handheldstudio.gameplay-recording", qos: .userInitiated)
    private let lock = NSLock()
    private var pending = 0
    private var finishing = false
    private var encoderOverloaded = false
    private var encoderFailed = false

    // Encoding state is confined to the writer queue.
    private var failure: Error?
    private var videoFrames: Int64 = 0
    private var audioFrames: Int64 = 0

    init(destination: URL, width: Int, height: Int, framesPerSecond: Double, sampleRate: Double) throws {
        guard destination.isFileURL, !destination.hasDirectoryPath else {
            throw GameplayCaptureIssue.invalidDestination(.mp4, destination)
        }
        guard (1...4096).contains(width), (1...4096).contains(height),
              (1...240).contains(framesPerSecond),
              sampleRate == 0 || (8_000...192_000).contains(sampleRate) else {
            throw GameplayCaptureIssue.invalidFormat(.mp4)
        }

        self.destination = destination
        fps = framesPerSecond
        audioRate = CMTimeScale(sampleRate.rounded())
        let evenWidth = width + width % 2
        let evenHeight = height + height % 2
        canvas = CGRect(x: 0, y: 0, width: evenWidth, height: evenHeight)
        pendingLimit = max(1, min(30, 24 * 1024 * 1024 / (evenWidth * evenHeight * 4)))
        stagingFolder = destination.deletingLastPathComponent()
            .appending(path: ".handheld-recording-\(UUID().uuidString)", directoryHint: .isDirectory)
        staging = stagingFolder.appending(path: "clip.mp4")
        scopedAccess = destination.startAccessingSecurityScopedResource()
        let releaseAccess = scopedAccess
        let partial = stagingFolder
        var createdStage = false
        var started = false
        defer {
            if !started {
                if createdStage { try? FileManager.default.removeItem(at: partial) }
                if releaseAccess { destination.stopAccessingSecurityScopedResource() }
            }
        }

        // Keep AVFoundation's own scratch files with the staged movie so they can be removed together.
        do {
            try FileManager.default.createDirectory(at: stagingFolder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw GameplayCaptureIssue.stagingFailed(.mp4, destination: destination, cause: error)
        }
        createdStage = true
        do { writer = try AVAssetWriter(outputURL: staging, fileType: .mp4) }
        catch { throw GameplayCaptureIssue.startupFailed(.mp4, cause: error) }
        writer.shouldOptimizeForNetworkUse = true
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: evenWidth,
            AVVideoHeightKey: evenHeight
        ])
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else { throw GameplayCaptureIssue.startupFailed(.mp4, cause: writer.error) }
        writer.add(videoInput)
        pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: evenWidth,
            kCVPixelBufferHeightKey as String: evenHeight,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])

        if audioRate > 0 {
            var stream = AudioStreamBasicDescription(
                mSampleRate: Double(audioRate), mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0
            )
            var format: CMAudioFormatDescription?
            let result = CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, asbd: &stream,
                layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                extensions: nil, formatDescriptionOut: &format
            )
            guard result == noErr, let format else {
                throw GameplayCaptureIssue.startupFailed(.mp4, cause: Self.statusError(result))
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000
            ], sourceFormatHint: format)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw GameplayCaptureIssue.startupFailed(.mp4, cause: writer.error) }
            writer.add(input)
            audioInput = input
            audioFormat = format
        } else {
            audioInput = nil
            audioFormat = nil
        }

        guard writer.startWriting() else { throw GameplayCaptureIssue.startupFailed(.mp4, cause: writer.error) }
        writer.startSession(atSourceTime: .zero)
        started = true
        ownsStagingOutput = true
    }

    deinit {
        guard ownsStagingOutput else { return }
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: stagingFolder)
        if scopedAccess { destination.stopAccessingSecurityScopedResource() }
    }

    @discardableResult
    func append(frame: CGImage, audio: UnsafePointer<Int16>?, audioFrames: Int) -> Bool {
        lock.withLock {
            guard !finishing, !encoderOverloaded, !encoderFailed else { return false }
            guard pending < pendingLimit else {
                encoderOverloaded = true
                return false
            }
            let pcm: Data?
            if let audio, audioRate > 0, (1...Int(audioRate)).contains(audioFrames) {
                pcm = Data(bytes: audio, count: audioFrames * 4)
            } else {
                pcm = nil
            }
            pending += 1
            queue.async { [self] in
                defer { lock.withLock { pending -= 1 } }
                guard failure == nil else { return }
                do {
                    try encode(frame, pcm: pcm)
                } catch {
                    failure = error
                    lock.withLock { encoderFailed = true }
                }
            }
            return true
        }
    }

    func finish(_ completion: @escaping (Result<URL, Error>) -> Void) {
        lock.withLock {
            guard !finishing else {
                DispatchQueue.main.async { completion(.failure(GameplayCaptureIssue.alreadyFinished(.mp4))) }
                return
            }
            finishing = true
            let overloaded = encoderOverloaded
            queue.async { [self] in
                do {
                    if let failure { throw failure }
                    if overloaded { throw GameplayCaptureIssue.encoderBusy(.mp4) }
                    guard videoFrames > 0 else { throw GameplayCaptureIssue.emptyRecording(.mp4) }
                    let end = videoTime(videoFrames)
                    if let audioInput {
                        let target = CMTimeConvertScale(end, timescale: audioRate, method: .roundTowardZero).value
                        if target > audioFrames {
                            try appendAudio(Data(count: Int(target - audioFrames) * 4), to: audioInput)
                        }
                        audioInput.markAsFinished()
                    }
                    videoInput.markAsFinished()
                    writer.endSession(atSourceTime: end)
                    writer.finishWriting { [self] in
                        complete(completion)
                    }
                } catch {
                    writer.cancelWriting()
                    try? FileManager.default.removeItem(at: stagingFolder)
                    DispatchQueue.main.async { completion(.failure(error)) }
                }
            }
        }
    }

    private func encode(_ image: CGImage, pcm: Data?) throws {
        let timestamp = videoTime(videoFrames)
        let pixel = try pixelBuffer(for: image)
        if let audioInput {
            let target = CMTimeConvertScale(timestamp, timescale: audioRate, method: .roundTowardZero).value
            let gap = target - audioFrames
            // Allow cores to deliver audio in batches. Fill longer gaps and silent recordings.
            if audioFrames == 0 && pcm == nil {
                try appendAudio(Data(count: Int(Double(audioRate) / fps) * 4), to: audioInput)
            } else if gap > Int64(audioRate / 20) {
                try appendAudio(Data(count: Int(gap) * 4), to: audioInput)
            }
            if let pcm { try appendAudio(pcm, to: audioInput) }
        }
        try waitUntilReady(videoInput)
        guard pixels.append(pixel, withPresentationTime: timestamp) else {
            throw GameplayCaptureIssue.encodingFailed(.mp4, cause: writer.error)
        }
        videoFrames += 1
    }

    private func videoTime(_ frame: Int64) -> CMTime {
        CMTime(seconds: Double(frame) / fps, preferredTimescale: 600_000)
    }

    private func pixelBuffer(for image: CGImage) throws -> CVPixelBuffer {
        guard let pool = pixels.pixelBufferPool else { throw GameplayCaptureIssue.encodingFailed(.mp4, cause: nil) }
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        guard status == kCVReturnSuccess, let buffer else {
            throw GameplayCaptureIssue.encodingFailed(.mp4, cause: Self.statusError(status))
        }
        let lockStatus = CVPixelBufferLockBaseAddress(buffer, [])
        guard lockStatus == kCVReturnSuccess else {
            throw GameplayCaptureIssue.encodingFailed(.mp4, cause: Self.statusError(lockStatus))
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let address = CVPixelBufferGetBaseAddress(buffer),
              let context = CGContext(data: address, width: Int(canvas.width), height: Int(canvas.height),
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: colors, bitmapInfo: info) else {
            throw GameplayCaptureIssue.encodingFailed(.mp4, cause: nil)
        }
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(canvas)
        context.interpolationQuality = .none
        let scale = min(canvas.width / CGFloat(image.width), canvas.height / CGFloat(image.height))
        let width = (CGFloat(image.width) * scale).rounded(.down)
        let height = (CGFloat(image.height) * scale).rounded(.down)
        context.draw(image, in: CGRect(x: ((canvas.width - width) / 2).rounded(.down),
                                      y: ((canvas.height - height) / 2).rounded(.down),
                                      width: width, height: height))
        return buffer
    }

    private func appendAudio(_ data: Data, to input: AVAssetWriterInput) throws {
        guard !data.isEmpty, let audioFormat else { return }
        var buffer: CMBlockBuffer?
        let allocation = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: data.count, flags: 0, blockBufferOut: &buffer
        )
        guard allocation == noErr, let buffer else {
            throw GameplayCaptureIssue.encodingFailed(.mp4, cause: Self.statusError(allocation))
        }
        let copied = data.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: buffer,
                                          offsetIntoDestination: 0, dataLength: data.count)
        }
        guard copied == noErr else { throw GameplayCaptureIssue.encodingFailed(.mp4, cause: Self.statusError(copied)) }
        let frames = data.count / 4
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: audioRate),
                                        presentationTimeStamp: CMTime(value: audioFrames, timescale: audioRate),
                                        decodeTimeStamp: .invalid)
        var sampleSize = 4
        var sample: CMSampleBuffer?
        let created = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: buffer, formatDescription: audioFormat,
            sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sample
        )
        guard created == noErr, let sample else {
            throw GameplayCaptureIssue.encodingFailed(.mp4, cause: Self.statusError(created))
        }
        try waitUntilReady(input)
        guard input.append(sample) else { throw GameplayCaptureIssue.encodingFailed(.mp4, cause: writer.error) }
        audioFrames += Int64(frames)
    }

    private func waitUntilReady(_ input: AVAssetWriterInput) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw GameplayCaptureIssue.encodingFailed(.mp4, cause: writer.error) }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw GameplayCaptureIssue.encoderBusy(.mp4) }
            Thread.sleep(forTimeInterval: 0.002)
        }
    }

    private func complete(_ completion: @escaping (Result<URL, Error>) -> Void) {
        let result: Result<URL, Error> = Result {
            guard writer.status == .completed else { throw GameplayCaptureIssue.finalizationFailed(.mp4, cause: writer.error) }
            guard Darwin.rename(staging.path, destination.path) == 0 else {
                let cause = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                throw GameplayCaptureIssue.publicationFailed(.mp4, destination: destination, cause: cause)
            }
            return destination
        }
        try? FileManager.default.removeItem(at: stagingFolder)
        DispatchQueue.main.async { completion(result) }
    }

    private static func statusError(_ status: OSStatus) -> (any Error)? {
        status == noErr ? nil : NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
}
