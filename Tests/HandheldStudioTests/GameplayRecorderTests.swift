import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import Testing
@testable import HandheldStudio

@MainActor
struct GameplayRecorderTests {
    @Test
    func encodesNativeCanvasAndStereoGameAudio() async throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "clip.mp4")
        let existing = Data("previous".utf8)
        try existing.write(to: destination)
        let recorder = try GameplayRecorder(destination: destination, width: 160, height: 144,
                                            framesPerSecond: 60, sampleRate: 32_768)
        let canvas = try makeFrame(width: 160, height: 144)
        for frame in 0..<30 {
            let start = frame * 32_768 / 60
            let end = (frame + 1) * 32_768 / 60
            let samples = (start..<end).flatMap { index -> [Int16] in
                let amplitude = sin(Double(index) * 440 * 2 * .pi / 32_768)
                return [Int16(amplitude * 12_000), Int16(amplitude * -6_000)]
            }
            let accepted = samples.withUnsafeBufferPointer { buffer in
                recorder.append(frame: canvas, audio: buffer.baseAddress, audioFrames: end - start)
            }
            #expect(accepted)
            try await Task.sleep(for: .milliseconds(6))
        }
        #expect(try Data(contentsOf: destination) == existing)
        try await finish(recorder)

        let asset = AVURLAsset(url: destination)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let dimensions = try await video.load(.naturalSize)
        #expect(dimensions == CGSize(width: 160, height: 144))
        let videoFormat = try #require(try await video.load(.formatDescriptions).first)
        let audioFormat = try #require(try await audio.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(videoFormat) == kCMVideoCodecType_H264)
        #expect(CMFormatDescriptionGetMediaSubType(audioFormat) == kAudioFormatMPEG4AAC)
        #expect(CMAudioFormatDescriptionGetStreamBasicDescription(audioFormat)?.pointee.mChannelsPerFrame == 2)
        #expect(CMAudioFormatDescriptionGetStreamBasicDescription(audioFormat)?.pointee.mSampleRate == 48_000)
        #expect(abs(try await asset.load(.duration).seconds - 0.5) < 0.045)

        let generator = AVAssetImageGenerator(asset: asset)
        let image = try await generator.image(at: .zero).image
        let upper = try color(image, x: 80, y: 30)
        let lower = try color(image, x: 80, y: 110)
        #expect(upper[0] > 180 && upper[2] < 55)
        #expect(lower[2] > 180 && lower[0] < 55)
        #expect(try decodeAudio(asset: asset, track: audio) > 1000)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names == ["clip.mp4"])
    }

    @Test
    func emptyRecordingKeepsExistingFileAndCleansUpTemporaryOutput() async throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "clip.mp4")
        let existing = Data("previous".utf8)
        try existing.write(to: destination)
        let recorder = try GameplayRecorder(destination: destination, width: 400, height: 480,
                                            framesPerSecond: 60, sampleRate: 0)
        await #expect(throws: (any Error).self) { try await finish(recorder) }
        await #expect(throws: (any Error).self) { try await finish(recorder) }
        #expect(try Data(contentsOf: destination) == existing)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names == ["clip.mp4"])
    }

    @Test
    func oversizedBurstStopsRecordingAndPreservesPreviousOutput() async throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: "clip.mp4")
        let existing = Data("previous".utf8)
        try existing.write(to: destination)
        let recorder = try GameplayRecorder(destination: destination, width: 400, height: 480,
                                            framesPerSecond: 60, sampleRate: 0)
        let canvas = try makeFrame(width: 400, height: 480)
        var accepted = 0
        while accepted < 500 && recorder.append(frame: canvas, audio: nil, audioFrames: 0) {
            accepted += 1
        }
        #expect(accepted > 0 && accepted < 500)
        await #expect(throws: (any Error).self) { try await finish(recorder) }
        #expect(try Data(contentsOf: destination) == existing)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names == ["clip.mp4"])
    }

    private func finish(_ recorder: GameplayRecorder) async throws {
        let _: URL = try await withCheckedThrowingContinuation { continuation in
            recorder.finish { continuation.resume(with: $0) }
        }
    }

    private func testFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "GameplayRecorderTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func makeFrame(width: Int, height: Int) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        return try #require(context.makeImage())
    }

    private func color(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let cropped = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                 bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return pixel
    }

    private func decodeAudio(asset: AVURLAsset, track: AVAssetTrack) throws -> Int {
        let reader = try AVAssetReader(asset: asset)
        let samples = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(samples)
        #expect(reader.startReading())
        var peak = 0
        while let sample = samples.copyNextSampleBuffer() {
            let block = try #require(CMSampleBufferGetDataBuffer(sample))
            let count = CMBlockBufferGetDataLength(block)
            var data = [Int16](repeating: 0, count: count / 2)
            let status = data.withUnsafeMutableBytes { buffer in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: buffer.baseAddress!)
            }
            #expect(status == noErr)
            peak = max(peak, data.map { abs(Int($0)) }.max() ?? 0)
        }
        #expect(reader.status == .completed)
        return peak
    }
}

extension RuntimeTests {
    @Test @MainActor
    func recordsPublicHomebrewAcrossFiveBuiltInPlatforms() async throws {
        let fixtures = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appending(path: ".build/fixtures", directoryHint: .isDirectory)
        let scratch = FileManager.default.temporaryDirectory.appending(path: "StudioGameCapture-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let paths = StudioPaths(data: scratch)
        let library = Library(paths: paths)
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { try? runtime.close() }

        let recordings = [
            ("dmg-acid2.gb", 160, 144),
            ("conways-conquerors.gbc", 160, 144),
            ("varooom-3d.gba", 240, 160),
            ("quina.nds", 256, 384),
            ("2048-3ds.3dsx", 400, 480)
        ]
        for (file, width, height) in recordings {
            let game = try #require(try library.insert([fixtures.appending(path: file)]))
            try runtime.open(game)
            try await Task.sleep(for: .milliseconds(650))
            let clip = scratch.appending(path: "\(game.platform.rawValue).mp4")
            try runtime.startRecording(to: clip)
            try await Task.sleep(for: .milliseconds(550))
            // Closing a game must still publish the recording from the just-closed session.
            try runtime.close()
            await withCheckedContinuation { continuation in
                runtime.stopRecording { continuation.resume() }
            }
            #expect(runtime.recordingError == nil)
            let asset = AVURLAsset(url: clip)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            #expect(try await track.load(.naturalSize) == CGSize(width: width, height: height))
            #expect(try await asset.load(.duration).seconds >= 0.18)
            if game.platform != .threeDS {
                #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
            }
        }
    }
}
