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
        #expect(try Self.decodeAudio(asset: asset, track: audio) > 1000)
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

    @Test(arguments: [RecordingFormat.mp4, .gif])
    func abandonedPreparedCaptureKeepsExistingOutputAndRemovesStaging(format: RecordingFormat) async throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appending(path: format == .mp4 ? "clip.mp4" : "clip.gif")
        let existing = Data("previous".utf8)
        try existing.write(to: destination)
        let image = try makeFrame(width: 160, height: 144)
        let prepared = try await GameplayCaptureController.prepare(format, to: destination, image: image,
            framesPerSecond: 60, sampleRate: 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
        await prepared.discard()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [destination.lastPathComponent])
        #expect(try Data(contentsOf: destination) == existing)
    }

    @Test(arguments: [RecordingFormat.mp4, .gif])
    func captureStartupKeepsTheDestinationAndUnderlyingStagingFailure(format: RecordingFormat) async throws {
        let folder = try testFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output: GameplayCaptureIssue.Output = format == .mp4 ? .mp4 : .gif
        let image = try makeFrame(width: 160, height: 144)
        let directory = URL(fileURLWithPath: folder.path, isDirectory: true)
        do {
            _ = try await GameplayCaptureController.prepare(format, to: directory, image: image, framesPerSecond: 60, sampleRate: 0)
            Issue.record("A directory was accepted as the recording output")
        } catch GameplayCaptureIssue.invalidDestination(let rejectedFormat, let target) {
            #expect(rejectedFormat == output)
            #expect(target == directory)
        }

        let unavailable = folder.appending(path: "Missing/clip.\(output.rawValue.lowercased())")
        do {
            _ = try await GameplayCaptureController.prepare(format, to: unavailable, image: image, framesPerSecond: 60, sampleRate: 0)
            Issue.record("The encoder started with no staging parent")
        } catch GameplayCaptureIssue.stagingFailed(let stagedFormat, let target, let cause) {
            #expect(stagedFormat == output)
            #expect(target == unavailable)
            #expect((cause as NSError).domain == NSCocoaErrorDomain)
            let message = RuntimeAlerts.message(for: GameplayCaptureIssue.stagingFailed(stagedFormat, destination: target, cause: cause))
            #expect(message.contains(target.lastPathComponent))
            #expect(message.contains(cause.localizedDescription))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test
    func captureAlertsKeepTheOriginalDiagnosticAndDistinguishEncoderAndFinalizationFailures() {
        let cause = NSError(domain: "TestCapture", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "The original diagnostic.",
            NSLocalizedFailureReasonErrorKey: "The codec stopped returning frames."
        ])
        let encodingIssue: any Error = GameplayCaptureIssue.encodingFailed(.mp4, cause: cause)
        let finalizationIssue: any Error = GameplayCaptureIssue.finalizationFailed(.mp4, cause: cause)
        let encoding = RuntimeAlerts.message(for: encodingIssue)
        let finalization = RuntimeAlerts.message(for: finalizationIssue)
        #expect(encoding != finalization)
        for message in [encoding, finalization] {
            #expect(message.contains("MP4"))
            #expect(message.contains(cause.localizedDescription))
            #expect(message.contains(cause.localizedFailureReason ?? "missing failure reason"))
        }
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

    fileprivate static func decodeAudio(asset: AVURLAsset, track: AVAssetTrack) throws -> Int {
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
    func captureStartupYieldsCancelsAndRejectsRetiredSession() async throws {
        let fixture = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/varooom-3d.gba")
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-capture-startup-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        let game = try #require(try library.insert([fixture]))
        try await runtime.openInBackground(game)
        runtime.togglePause()
        try await waitForMacCoreTestCondition("The GBA did not settle before recording startup") {
            runtime.paused && !runtime.hasContinuousFrameInFlight && runtime.video.frame != nil
        }
        let pausedFrame = try #require(runtime.video.frame)
        let sessionID = try #require(runtime.snapshotSessionIdentity)
        let output = folder.appending(path: "cancelled.mp4")

        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        let runLoop = MainRunLoopProbe()
        defer { runLoop.stop() }
        let starting = Task { @MainActor in try await runtime.startRecording(to: output, sessionID: sessionID) }
        do {
            try await waitForMacCoreTestCondition("Starting a recording blocked MainActor behind an accepted core job") {
                gate.isHoldingWorker && runtime.isGameTransitionInProgress && runLoop.ticks >= 4
            }
            #expect(runtime.recordingState == .idle)
            #expect(runtime.video.frame === pausedFrame)
            #expect(!FileManager.default.fileExists(atPath: output.path))
        } catch {
            starting.cancel()
            gate.release()
            _ = await starting.result
            throw error
        }
        starting.cancel()
        gate.release()
        await #expect(throws: CancellationError.self) { try await starting.value }
        #expect(runtime.paused && !runtime.isGameTransitionInProgress && runtime.recordingState == .idle)
        #expect(runtime.video.frame === pausedFrame)
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).allSatisfy {
            !$0.hasPrefix(".handheld-recording-")
        })

        try await runtime.closeInBackground()
        try await runtime.openInBackground(game)
        #expect(runtime.snapshotSessionIdentity != sessionID)
        let screenshot = folder.appending(path: "stale.png")
        await #expect(throws: CancellationError.self) {
            try await runtime.screenshot(to: screenshot, sessionID: sessionID)
        }
        await #expect(throws: CancellationError.self) {
            try await runtime.startRecording(to: output, sessionID: sessionID)
        }
        #expect(runtime.recordingState == .idle)
        #expect(!FileManager.default.fileExists(atPath: screenshot.path))
        #expect(!FileManager.default.fileExists(atPath: output.path))

        try await waitForMacCoreTestCondition("The reopened GBA did not produce a frame to export") { runtime.video.frame != nil }
        let current = try #require(runtime.snapshotSessionIdentity)
        let blocked = folder.appending(path: "Missing/blocked.png")
        do {
            try await runtime.screenshot(to: blocked, sessionID: current)
            Issue.record("A screenshot was written without a destination parent")
        } catch GameplayCaptureIssue.publicationFailed(.png, let destination, let cause) {
            #expect(destination == blocked)
            #expect((cause as NSError).domain == NSCocoaErrorDomain)
        }
    }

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
        defer { runtime.terminate() }

        let recordings = [
            ("dmg-acid2.gb", 160, 144),
            ("conways-conquerors.gbc", 160, 144),
            ("varooom-3d.gba", 240, 160),
            ("quina.nds", 256, 384),
            ("2048-3ds.3dsx", 400, 480)
        ]
        for (file, width, height) in recordings {
            let game = try #require(try library.insert([fixtures.appending(path: file)]))
            try await runtime.openInBackground(game)
            try await Task.sleep(for: .milliseconds(650))
            let clip = scratch.appending(path: "\(game.platform.rawValue).mp4")
            let sessionID = try #require(runtime.snapshotSessionIdentity)
            try await runtime.startRecording(to: clip, sessionID: sessionID)
            #expect(runtime.muted)
            try await Task.sleep(for: .milliseconds(550))
            // Closing a game must still publish the recording from the just-closed session.
            try await runtime.closeInBackground()
            await withCheckedContinuation { continuation in
                runtime.stopRecording { continuation.resume() }
            }
            #expect(runtime.recordingError == nil)
            let asset = AVURLAsset(url: clip)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            #expect(try await track.load(.naturalSize) == CGSize(width: width, height: height))
            #expect(try await asset.load(.duration).seconds >= 0.18)
            if game.platform != .threeDS {
                let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                #expect(audioTracks.count == 1)
                if file == "quina.nds" {
                    let audio = try #require(audioTracks.first)
                    #expect(try GameplayRecorderTests.decodeAudio(asset: asset, track: audio) > 100,
                            "Muted playback must still record Quina's game audio")
                }
            }
        }
    }
}
