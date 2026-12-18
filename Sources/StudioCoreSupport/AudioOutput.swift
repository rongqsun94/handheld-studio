import AVFoundation
import Foundation

public final class AudioOutput {
    private struct InvalidAudioFormat: LocalizedError {
        var errorDescription: String? { "无法初始化声音。" }
    }
    private let engine: AVAudioEngine
    private let lock = NSLock()
    private var ring = [Float](repeating: 0, count: 16_384)
    private var reader = 0
    private var writer = 0
    private var count = 0
    private var source: AVAudioSourceNode?

    public init(engine: AVAudioEngine = AVAudioEngine()) {
        self.engine = engine
    }

    public var volume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = newValue }
    }

    public func start(sampleRate: Double) throws {
        guard !engine.isRunning else { return }
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        ) else { throw InvalidAudioFormat() }
        if let source { engine.detach(source) }
        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, buffers in
            self?.render(Int(frameCount), into: buffers)
            return noErr
        }
        source = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        clear()
        engine.prepare()
        try engine.start()
    }

    public func enqueue(_ samples: UnsafePointer<Int16>, frames: Int) {
        guard lock.try() else { return }
        defer { lock.unlock() }
        for index in 0..<(frames * 2) {
            if count == ring.count {
                reader = (reader + 1) % ring.count
                count -= 1
            }
            ring[writer] = Float(samples[index]) / 32768
            writer = (writer + 1) % ring.count
            count += 1
        }
    }

    public func clear() {
        lock.lock()
        reader = 0
        writer = 0
        count = 0
        lock.unlock()
    }

    public func stop() {
        engine.stop()
        clear()
    }

    private func render(_ frames: Int, into list: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard buffers.count == 2, let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
              let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return }
        guard lock.try() else {
            left.update(repeating: 0, count: frames)
            right.update(repeating: 0, count: frames)
            return
        }
        defer { lock.unlock() }
        for index in 0..<frames {
            if count >= 2 {
                left[index] = ring[reader]
                right[index] = ring[(reader + 1) % ring.count]
                reader = (reader + 2) % ring.count
                count -= 2
            } else {
                left[index] = 0
                right[index] = 0
            }
        }
    }
}
