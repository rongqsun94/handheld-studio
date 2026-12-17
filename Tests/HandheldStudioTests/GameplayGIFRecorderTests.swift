import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import HandheldStudio

@MainActor
struct GameplayGIFRecorderTests {
    @Test
    func fitsBothScreensAndPreservesAnimationAtTheGuestFrameRate() async throws {
        let folder = try makeGIFTestFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "dual-screen.gif")
        let previous = Data("previous recording".utf8)
        try previous.write(to: destination)
        let guestRate = 59.7275
        let recorder = try GameplayGIFRecorder(destination: destination, width: 512, height: 768,
                                               framesPerSecond: guestRate)
        let start = try testGIFCanvas(width: 512, height: 768, upperIsRed: true)
        let end = try testGIFCanvas(width: 512, height: 768, upperIsRed: false)
        for index in 0..<60 {
            #expect(recorder.append(frame: index < 30 ? start : end))
            if index.isMultiple(of: 3) { try await Task.sleep(for: .milliseconds(6)) }
        }
        #expect(try Data(contentsOf: destination) == previous)
        #expect(try await finishGIF(recorder) == destination)

        let clip = try GIFClip(destination)
        #expect((19...21).contains(clip.frameCount))
        #expect(abs(clip.duration - 60 / guestRate) <= 0.055)
        #expect(clip.loopCount == 0)
        let first = try clip.image(at: 0)
        let last = try clip.image(at: clip.frameCount - 1)
        #expect(first.width == 320 && first.height == 480)
        #expect(last.width == first.width && last.height == first.height)
        try expectGIFColor(first, at: CGPoint(x: 160, y: 120), isRed: true)
        try expectGIFColor(first, at: CGPoint(x: 160, y: 360), isRed: false)
        try expectGIFColor(last, at: CGPoint(x: 160, y: 120), isRed: false)
        try expectGIFColor(last, at: CGPoint(x: 160, y: 360), isRed: true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [destination.lastPathComponent])
    }

    @Test
    func emptyGIFKeepsExistingDestinationAndCleansUp() async throws {
        let folder = try makeGIFTestFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "keep.gif")
        let previous = Data("previous recording".utf8)
        try previous.write(to: destination)
        let recorder = try GameplayGIFRecorder(destination: destination, width: 160, height: 144,
                                               framesPerSecond: 60)
        await #expect(throws: (any Error).self) { try await finishGIF(recorder) }
        #expect(try Data(contentsOf: destination) == previous)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [destination.lastPathComponent])
    }

    @Test
    func failedPublishPreservesTheDestinationAndCleansUp() async throws {
        let folder = try makeGIFTestFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = URL(fileURLWithPath: folder.appending(path: "blocked.gif").path, isDirectory: false)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let sentinel = destination.appending(path: "existing")
        let previous = Data("existing directory contents".utf8)
        try previous.write(to: sentinel)
        let recorder = try GameplayGIFRecorder(destination: destination, width: 16, height: 12,
                                               framesPerSecond: 60)
        let frame = try testGIFCanvas(width: 16, height: 12, upperIsRed: true)
        for _ in 0..<6 { #expect(recorder.append(frame: frame)) }
        await #expect(throws: (any Error).self) { try await finishGIF(recorder) }
        #expect(try Data(contentsOf: sentinel) == previous)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [destination.lastPathComponent])
    }

    @Test
    func requestsAutomaticStopAtTheMaximumGuestDuration() async throws {
        let folder = try makeGIFTestFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "limit.gif")
        let rate = 60.0
        let recorder = try GameplayGIFRecorder(destination: destination, width: 16, height: 12,
                                               framesPerSecond: rate)
        let frame = try testGIFCanvas(width: 16, height: 12, upperIsRed: true)
        let maximumInputCount = Int(GameplayGIFRecorder.maximumDuration * rate)
        var firstStopRequest: Int?
        for index in 1...(maximumInputCount + 2) {
            if !recorder.append(frame: frame) {
                firstStopRequest = index
                break
            }
            if index.isMultiple(of: 12) { try await Task.sleep(for: .milliseconds(3)) }
        }
        let stop = try #require(firstStopRequest)
        #expect((maximumInputCount...(maximumInputCount + 1)).contains(stop))
        _ = try await finishGIF(recorder)
        let clip = try GIFClip(destination)
        #expect(abs(clip.duration - GameplayGIFRecorder.maximumDuration) <= 0.055)
        #expect((299...301).contains(clip.frameCount))
        let image = try clip.image(at: 0)
        #expect(image.width == 16 && image.height == 12)
    }
}

extension RuntimeTests {
    @Test @MainActor
    func recordsGIFsAcrossFiveBuiltInPlatforms() async throws {
        let fixtures = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appending(path: ".build/fixtures", directoryHint: .isDirectory)
        let folder = try makeGIFTestFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { try? runtime.close() }

        for (file, width, height) in [
            ("dmg-acid2.gb", 160, 144),
            ("conways-conquerors.gbc", 160, 144),
            ("varooom-3d.gba", 240, 160),
            ("quina.nds", 256, 384),
            ("2048-3ds.3dsx", 400, 480)
        ] {
            let game = try #require(try library.insert([fixtures.appending(path: file)]))
            try runtime.open(game)
            try await Task.sleep(for: .milliseconds(650))
            let destination = folder.appending(path: "\(game.platform.rawValue).gif")
            try runtime.startGIFRecording(to: destination)
            #expect(runtime.recordingFormat == .gif)
            #expect(runtime.recordingState == .recording)
            #expect(throws: StudioError.self) {
                try runtime.startRecording(to: folder.appending(path: "unexpected.mp4"))
            }
            try await Task.sleep(for: .milliseconds(550))
            try runtime.close()
            await withCheckedContinuation { continuation in
                runtime.stopRecording { continuation.resume() }
            }
            #expect(runtime.recordingState == .idle)
            #expect(runtime.recordingError == nil)

            let clip = try GIFClip(destination)
            #expect(clip.frameCount >= 4)
            #expect(clip.duration >= 0.18)
            let image = try clip.image(at: clip.frameCount - 1)
            #expect(image.width == width && image.height == height)
        }
    }
}

private struct GIFClip {
    private let source: CGImageSource
    let frameCount: Int
    let duration: TimeInterval
    let loopCount: Int?

    init(_ url: URL) throws {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let type = try #require(CGImageSourceGetType(source))
        #expect(type as String == UTType.gif.identifier)
        #expect(CGImageSourceGetStatus(source) == .statusComplete)
        self.source = source
        frameCount = CGImageSourceGetCount(source)
        let properties = CGImageSourceCopyProperties(source, nil) as? [String: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
        loopCount = gif?[kCGImagePropertyGIFLoopCount as String] as? Int
        var total: TimeInterval = 0
        for index in 0..<frameCount {
            let delay = try #require(Self.frameDelay(source, at: index))
            #expect(delay > 0)
            total += delay
        }
        duration = total
    }

    func image(at index: Int) throws -> CGImage {
        try #require(CGImageSourceCreateImageAtIndex(source, index, nil))
    }

    private static func frameDelay(_ source: CGImageSource, at index: Int) -> TimeInterval? {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
        return (gif?[kCGImagePropertyGIFUnclampedDelayTime as String]
            ?? gif?[kCGImagePropertyGIFDelayTime as String]) as? TimeInterval
    }
}

private func makeGIFTestFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "GameplayGIFTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
}

@MainActor
private func finishGIF(_ recorder: GameplayGIFRecorder) async throws -> URL {
    try await withCheckedThrowingContinuation { continuation in
        recorder.finish { continuation.resume(with: $0) }
    }
}

private func testGIFCanvas(width: Int, height: Int, upperIsRed: Bool) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let middle = height / 2
    let red: CGFloat = upperIsRed ? 1 : 0
    context.setFillColor(red: 1 - red, green: 0, blue: red, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: middle))
    context.setFillColor(red: red, green: 0, blue: 1 - red, alpha: 1)
    context.fill(CGRect(x: 0, y: middle, width: width, height: height - middle))
    return try #require(context.makeImage())
}

private func expectGIFColor(_ image: CGImage, at point: CGPoint, isRed: Bool) throws {
    let crop = try #require(image.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1))))
    var pixel = [UInt8](repeating: 0, count: 4)
    try pixel.withUnsafeMutableBytes { bytes in
        let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    let selected = isRed ? 0 : 2
    let opposite = isRed ? 2 : 0
    #expect(pixel[selected] > 180 && pixel[opposite] < 60)
}
