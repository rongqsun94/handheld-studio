import AVFoundation
import Foundation
import StudioCoreSupport
import Testing
@testable import HandheldStudio

@Suite
struct PlaybackVolumeTests {
    @Test
    func audioErrorsUseTheMacFallbackMessages() {
        #expect(RuntimeAlerts.audioUnavailable(AudioOutputError.invalidFormat) == "声音暂不可用：无法初始化声音。")
        #expect(RuntimeAlerts.audioUnavailable(AudioOutputError.bufferUnavailable) == "声音暂不可用：无法分配声音缓冲区。")
        let error = NSError(domain: "TestAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Audio route unavailable"])
        #expect(RuntimeAlerts.audioUnavailable(error) == "声音暂不可用：Audio route unavailable")
    }

    @Test @MainActor
    func remembersVolumeAcrossRuntimeInstances() throws {
        let suite = "HandheldStudio.VolumeTests.\(UUID())"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let paths = StudioPaths()

        let first = Runtime(paths: paths, preferences: preferences)
        #expect(first.volume == 1)
        first.setVolume(0.35)
        first.muted = true
        #expect(first.volume == 0.35)
        first.muted = false
        first.setVolume(.nan)

        let reopened = Runtime(paths: paths, preferences: preferences)
        #expect(reopened.volume == 0.35)
        reopened.setVolume(-1)
        #expect(reopened.volume == 0)
        reopened.setVolume(2)
        #expect(reopened.volume == 1)
    }

    @Test @MainActor
    func mixerAttenuatesTheAudioItRenders() throws {
        let engine = AVAudioEngine()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let frameCount: AVAudioFrameCount = 256
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: frameCount)
        let output = AudioOutput(engine: engine)
        try output.start(sampleRate: format.sampleRate)
        defer { output.stop() }

        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        let samples = [Int16](repeating: 16_384, count: Int(frameCount) * 2)

        func peak(at volume: Float) throws -> Float {
            output.volume = volume
            // Give the mixer time to reach the new value before reading its output.
            for _ in 0..<12 {
                samples.withUnsafeBufferPointer { samples in
                    output.enqueue(samples.baseAddress!, frames: Int(frameCount))
                }
                let result = try engine.renderOffline(frameCount, to: buffer)
                try #require(result == .success)
            }
            let channels = try #require(buffer.floatChannelData)
            let rendered = UnsafeBufferPointer(start: channels[0], count: Int(buffer.frameLength))
            return rendered.map(abs).max() ?? 0
        }

        let full = try peak(at: 1)
        let quarter = try peak(at: 0.25)
        let silent = try peak(at: 0)
        #expect(full > 0.1)
        #expect(abs(quarter - full * 0.25) < 0.001)
        #expect(silent < 0.0001)
    }

    @Test @MainActor
    func performanceCountersSeparateUnderrunsFromOverwrittenFrames() throws {
        let engine = AVAudioEngine()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let frameCount: AVAudioFrameCount = 256
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: frameCount)
        let output = AudioOutput(engine: engine, collectsPerformance: true)
        try output.start(sampleRate: format.sampleRate)
        defer { output.stop() }

        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        #expect(try engine.renderOffline(frameCount, to: buffer) == .success)
        let empty = try #require(output.performanceCounters)
        #expect(empty.requestedFrames > 0)
        #expect(empty.underrunFrames == empty.requestedFrames)
        #expect(empty.renderLockMisses == 0)
        #expect(empty.contentionSilenceFrames == 0)

        let frames = 9_000
        let samples = [Int16](repeating: 16_384, count: frames * 2)
        samples.withUnsafeBufferPointer { samples in
            output.enqueue(samples.baseAddress!, frames: frames)
        }
        let queued = try #require(output.performanceCounters)
        #expect(queued.enqueuedFrames == UInt64(frames))
        #expect(queued.overwrittenFrames > 0)
        #expect(queued.producerDroppedFrames == 0)

        output.stop()
        output.resetPerformanceCounters()
        let reset = try #require(output.performanceCounters)
        #expect(reset.underrunFrames == 0)
        #expect(reset.overwrittenFrames == 0)
        #expect(reset.enqueuedFrames == 0)
    }
}
