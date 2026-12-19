import AudioToolbox
import Foundation

enum MicrophoneClip {
    static let maximumSeconds = 10

    static func readInBackground(_ url: URL, sampleRate: UInt32) async throws -> [Int16] {
        let decode = Task.detached(priority: .userInitiated) { try read(url, sampleRate: sampleRate) }
        return try await withTaskCancellationHandler {
            try await decode.value
        } onCancel: {
            decode.cancel()
        }
    }

    static func read(_ url: URL, sampleRate: UInt32) throws -> [Int16] {
        try Task.checkCancellation()
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let unreadable = StudioError("无法读取麦克风音频文件。")
        guard url.isFileURL, sampleRate > 0 else { throw unreadable }

        var reference: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(url as CFURL, &reference) == noErr, let file = reference else {
            throw unreadable
        }
        defer { ExtAudioFileDispose(file) }

        var source = AudioStreamBasicDescription()
        var propertySize = UInt32(MemoryLayout.size(ofValue: source))
        guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &propertySize, &source) == noErr,
              (1...32).contains(source.mChannelsPerFrame) else { throw unreadable }
        let channels = Int(source.mChannelsPerFrame)
        let frameBytes = source.mChannelsPerFrame * UInt32(MemoryLayout<Int16>.size)
        var format = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
            mBytesPerPacket: frameBytes, mFramesPerPacket: 1, mBytesPerFrame: frameBytes,
            mChannelsPerFrame: source.mChannelsPerFrame, mBitsPerChannel: 16, mReserved: 0
        )
        guard ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                      UInt32(MemoryLayout.size(ofValue: format)), &format) == noErr else {
            throw unreadable
        }

        let limit = Int(sampleRate) * maximumSeconds
        let chunkFrames = 4096
        var chunk = [Int16](repeating: 0, count: chunkFrames * channels)
        var output: [Int16] = []
        output.reserveCapacity(limit)
        while output.count < limit {
            try Task.checkCancellation()
            var frames = UInt32(min(chunkFrames, limit - output.count))
            let status = chunk.withUnsafeMutableBufferPointer { samples in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: source.mChannelsPerFrame, mDataByteSize: frames * frameBytes,
                    mData: samples.baseAddress
                ))
                return ExtAudioFileRead(file, &frames, &list)
            }
            guard status == noErr else { throw unreadable }
            if frames == 0 { break }

            // Preserve all channels, including recordings with a silent left channel.
            for start in stride(from: 0, to: Int(frames) * channels, by: channels) {
                let sum = chunk[start..<(start + channels)].reduce(Int32(0)) { $0 + Int32($1) }
                output.append(Int16(sum / Int32(channels)))
            }
        }
        guard !output.isEmpty else { throw StudioError("音频文件是空的。") }
        return output
    }
}
