import AVFoundation
import Foundation
import StudioCoreSupport
import Testing
@testable import HandheldStudio

@Suite
struct PlaybackVolumeTests {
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
}
