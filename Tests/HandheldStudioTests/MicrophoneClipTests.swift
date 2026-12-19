import AVFAudio
import Foundation
import Testing
@testable import HandheldStudio

@Test
func importsStereoMicrophoneClipAsBoundedMonoPCM() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "MicClipTest-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "right-channel.wav")
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
    let sampleRate: UInt32 = 47_605
    let frames = AVAudioFrameCount(format.sampleRate * Double(MicrophoneClip.maximumSeconds + 1))
    do {
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let file = try AVAudioFile(forWriting: source, settings: settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let channels = try #require(buffer.floatChannelData)
        for index in 0..<Int(frames) {
            channels[0][index] = 0
            channels[1][index] = Float(sin(2 * .pi * 440 * Double(index) / format.sampleRate)) * 0.7
        }
        try file.write(from: buffer)
    }

    let samples = try await MicrophoneClip.readInBackground(source, sampleRate: sampleRate)
    #expect(samples.count == Int(sampleRate) * MicrophoneClip.maximumSeconds)
    #expect(samples.prefix(Int(sampleRate)).max() ?? 0 > 1_000)
    #expect(samples.prefix(Int(sampleRate)).min() ?? 0 < -1_000)
    await #expect(throws: StudioError.self) {
        try await MicrophoneClip.readInBackground(folder.appending(path: "missing.wav"), sampleRate: sampleRate)
    }
}
