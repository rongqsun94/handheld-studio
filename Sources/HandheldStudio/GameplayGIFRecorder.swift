import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Samples guest presentation frames and writes a silent, looping GIF.
final class GameplayGIFRecorder {
    private enum RecordingError: LocalizedError {
        case invalidFormat, cannotStart, emptyRecording, writeFailed, encoderBusy, alreadyFinished

        var errorDescription: String? {
            switch self {
            case .invalidFormat: "此游戏的画面格式无法录制为 GIF。"
            case .cannotStart: "无法启动 GIF 录制。"
            case .emptyRecording: "没有可保存的游戏画面。"
            case .writeFailed: "无法编码游戏 GIF。"
            case .encoderBusy: "GIF 编码器无法跟上游戏速度。"
            case .alreadyFinished: "此 GIF 录制已结束。"
            }
        }
    }

    static let maximumDuration: TimeInterval = 15
    private static let maximumFPS = 20.0
    private static let maximumSamples = Int(maximumDuration * maximumFPS)
    private static let maximumDimension = 480
    private static let pendingImageLimit = 12
    private static let pendingByteLimit = 32 * 1024 * 1024

    private let destination: URL
    private let stagingFolder: URL
    private let staging: URL
    private let scopedAccess: Bool
    private let writer: FileHandle
    private let width: Int
    private let height: Int
    private let guestFPS: Double
    private let sampleFPS: Double
    private let maximumGuestFrames: Int

    private let queue = DispatchQueue(label: "app.handheldstudio.gif-recording", qos: .userInitiated)
    private let lock = NSLock()
    private var guestFrames = 0
    private var scheduledSamples = 0
    private var pendingImages = 0
    private var pendingBytes = 0
    private var finishing = false
    private var failure: Error?

    // Hold one compressed sample until its duration is known. File writes run on this queue.
    private var lastSample: (image: GIFImage, centiseconds: Int)?

    init(destination: URL, width: Int, height: Int, framesPerSecond: Double) throws {
        guard destination.isFileURL, !destination.hasDirectoryPath,
              (1...4096).contains(width), (1...4096).contains(height),
              (1...240).contains(framesPerSecond) else {
            throw RecordingError.invalidFormat
        }

        let scale = min(1, Double(Self.maximumDimension) / Double(max(width, height)))
        self.width = max(1, Int((Double(width) * scale).rounded()))
        self.height = max(1, Int((Double(height) * scale).rounded()))
        guestFPS = framesPerSecond
        sampleFPS = min(Self.maximumFPS, framesPerSecond)
        maximumGuestFrames = Int(Self.maximumDuration * framesPerSecond)
        self.destination = destination
        stagingFolder = destination.deletingLastPathComponent()
            .appending(path: ".handheld-gif-\(UUID().uuidString)", directoryHint: .isDirectory)
        staging = stagingFolder.appending(path: "clip.gif")
        scopedAccess = destination.startAccessingSecurityScopedResource()

        let partial = stagingFolder
        let releaseAccess = scopedAccess
        var createdStage = false
        var started = false
        defer {
            if !started {
                if createdStage { try? FileManager.default.removeItem(at: partial) }
                if releaseAccess { destination.stopAccessingSecurityScopedResource() }
            }
        }
        try FileManager.default.createDirectory(at: stagingFolder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        createdStage = true
        var prologue = Data("GIF89a".utf8)
        Self.appendGIFWord(self.width, to: &prologue)
        Self.appendGIFWord(self.height, to: &prologue)
        // No global palette. Each image carries the palette that ImageIO used to encode it.
        prologue.append(contentsOf: [0x70, 0, 0, 0x21, 0xff, 11])
        prologue.append(contentsOf: "NETSCAPE2.0".utf8)
        prologue.append(contentsOf: [3, 1, 0, 0, 0]) // Loop indefinitely.
        try prologue.write(to: staging, options: .withoutOverwriting)
        writer = try FileHandle(forWritingTo: staging)
        try writer.seekToEnd()
        started = true
    }

    deinit {
        try? writer.close()
        try? FileManager.default.removeItem(at: stagingFolder)
        if scopedAccess { destination.stopAccessingSecurityScopedResource() }
    }

    /// Returns false when the caller should finish, including after the last eligible guest frame.
    @discardableResult
    func append(frame: CGImage) -> Bool {
        lock.withLock {
            guard !finishing, failure == nil, guestFrames < maximumGuestFrames else { return false }
            let guestTime = Double(guestFrames) / guestFPS
            guestFrames += 1
            let sampleTime = Double(scheduledSamples) / sampleFPS
            if scheduledSamples < Self.maximumSamples, guestTime + 0.5 / guestFPS >= sampleTime {
                let (frameBytes, overflow) = frame.bytesPerRow.multipliedReportingOverflow(by: frame.height)
                guard !overflow, frameBytes <= Self.pendingByteLimit - pendingBytes,
                      pendingImages < Self.pendingImageLimit else {
                    failure = RecordingError.encoderBusy
                    return false
                }
                pendingImages += 1
                pendingBytes += frameBytes
                scheduledSamples += 1
                let centiseconds = Int((sampleTime * 100).rounded())
                queue.async { [self] in
                    defer {
                        lock.withLock {
                            pendingImages -= 1
                            pendingBytes -= frameBytes
                        }
                    }
                    autoreleasepool { record(frame, at: centiseconds) }
                }
            }
            return guestFrames < maximumGuestFrames
        }
    }

    func finish(_ completion: @escaping (Result<URL, Error>) -> Void) {
        lock.withLock {
            guard !finishing else {
                DispatchQueue.main.async { completion(.failure(RecordingError.alreadyFinished)) }
                return
            }
            finishing = true
            let centiseconds = Int((Double(guestFrames) / guestFPS * 100).rounded())
            queue.async { [self] in
                let result = Result { try finalize(at: centiseconds) }
                try? writer.close()
                try? FileManager.default.removeItem(at: stagingFolder)
                DispatchQueue.main.async { completion(result) }
            }
        }
    }

    private func record(_ image: CGImage, at centiseconds: Int) {
        guard lock.withLock({ failure == nil }) else { return }
        do {
            guard let canvas = resized(image) else { throw RecordingError.writeFailed }
            let encoded = try GIFImage(canvas)
            try writeLastSample(endingAt: centiseconds)
            lastSample = (encoded, centiseconds)
        } catch {
            lock.withLock { failure = error }
        }
    }

    private func resized(_ image: CGImage) -> CGImage? {
        if image.width == width, image.height == height { return image }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .none
        let scale = min(1, Double(width) / Double(image.width), Double(height) / Double(image.height))
        let fittedWidth = max(1, Int((Double(image.width) * scale).rounded()))
        let fittedHeight = max(1, Int((Double(image.height) * scale).rounded()))
        context.draw(image, in: CGRect(x: (width - fittedWidth) / 2, y: (height - fittedHeight) / 2,
                                      width: fittedWidth, height: fittedHeight))
        return context.makeImage()
    }

    private func writeLastSample(endingAt centiseconds: Int) throws {
        guard let lastSample else { return }
        // GIF stores centiseconds. Keep very short final samples playable on common viewers.
        let delay = max(2, centiseconds - lastSample.centiseconds)
        let transparency = lastSample.image.transparency
        var control = Data([0x21, 0xf9, 4, transparency == nil ? 0x04 : 0x09])
        Self.appendGIFWord(delay, to: &control)
        control.append(contentsOf: [transparency ?? 0, 0])
        try writer.write(contentsOf: control)
        try writer.write(contentsOf: lastSample.image.block)
        self.lastSample = nil
    }

    private func finalize(at centiseconds: Int) throws -> URL {
        if let failure = lock.withLock({ failure }) { throw failure }
        guard lastSample != nil else { throw RecordingError.emptyRecording }
        try writeLastSample(endingAt: centiseconds)
        try writer.write(contentsOf: Data([0x3b]))
        try writer.synchronize()
        try writer.close()
        guard Darwin.rename(staging.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return destination
    }

    private static func appendGIFWord(_ value: Int, to data: inout Data) {
        var word = UInt16(value).littleEndian
        withUnsafeBytes(of: &word) { data.append(contentsOf: $0) }
    }

    /// ImageIO buffers complete animations. Encode each frame independently, then stream its
    /// already-compressed image block with a local palette so the animation needs constant memory.
    private struct GIFImage {
        let block: Data
        let transparency: UInt8?

        init(_ image: CGImage) throws {
            let output = NSMutableData()
            guard let encoder = CGImageDestinationCreateWithData(output, UTType.gif.identifier as CFString,
                                                                 1, nil) else {
                throw RecordingError.cannotStart
            }
            CGImageDestinationAddImage(encoder, image, nil)
            guard CGImageDestinationFinalize(encoder) else { throw RecordingError.writeFailed }
            let bytes = output as Data
            guard bytes.count >= 13, bytes.prefix(3).elementsEqual("GIF".utf8), bytes.last == 0x3b else {
                throw RecordingError.writeFailed
            }

            // GIF89a Logical Screen Descriptor, followed by an optional global color table.
            let globalFlags = bytes[10]
            let globalEntries = globalFlags & 0x80 == 0 ? 0 : Self.paletteBytes(globalFlags)
            let globalEnd = 13 + globalEntries
            var cursor = globalEnd
            var transparentColor: UInt8?
            while cursor + 2 < bytes.count, bytes[cursor] == 0x21 {
                if bytes[cursor + 1] == 0xf9, cursor + 7 < bytes.count, bytes[cursor + 2] == 4,
                   bytes[cursor + 3] & 1 == 1 {
                    transparentColor = bytes[cursor + 6]
                }
                cursor = try Self.endOfSubBlocks(bytes, startingAt: cursor + 2)
            }

            let descriptorEnd = cursor + 10
            guard descriptorEnd < bytes.count, bytes[cursor] == 0x2c else { throw RecordingError.writeFailed }
            let imageFlags = bytes[descriptorEnd - 1]
            let hasLocalTable = imageFlags & 0x80 != 0
            let dataOffset = descriptorEnd + (hasLocalTable ? Self.paletteBytes(imageFlags) : 0)
            guard dataOffset < bytes.count,
                  try Self.endOfSubBlocks(bytes, startingAt: dataOffset + 1) == bytes.count - 1 else {
                throw RecordingError.writeFailed
            }
            if hasLocalTable {
                block = Data(bytes[cursor..<bytes.count - 1])
            } else {
                guard globalEntries > 0 else { throw RecordingError.writeFailed }
                var localImage = Data(bytes[cursor..<descriptorEnd - 1])
                localImage.append(0x80 | (imageFlags & 0x40) | (globalFlags & 0x07))
                localImage.append(bytes[13..<globalEnd])
                localImage.append(bytes[dataOffset..<bytes.count - 1])
                block = localImage
            }
            transparency = transparentColor
        }

        private static func paletteBytes(_ flags: UInt8) -> Int {
            (2 << Int(flags & 0x07)) * 3
        }

        private static func endOfSubBlocks(_ bytes: Data, startingAt start: Int) throws -> Int {
            var cursor = start
            while cursor < bytes.count {
                let size = Int(bytes[cursor])
                cursor += 1
                if size == 0 { return cursor }
                cursor += size
            }
            throw RecordingError.writeFailed
        }
    }
}
