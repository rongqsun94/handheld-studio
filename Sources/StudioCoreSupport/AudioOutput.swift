import AVFoundation
import Foundation
import RetroBridge

public struct AudioPerformanceCounters: Encodable, Sendable {
    public let enqueuedFrames: UInt64
    public let overwrittenFrames: UInt64
    public let producerLockMisses: UInt64
    public let producerDroppedFrames: UInt64
    public let requestedFrames: UInt64
    public let underrunFrames: UInt64
    public let renderLockMisses: UInt64
    public let contentionSilenceFrames: UInt64
    public let overrunSilenceFrames: UInt64
    public let resetSilenceFrames: UInt64
    public let resetDroppedFrames: UInt64

    fileprivate init(_ snapshot: RBAudioMetricsSnapshot) {
        enqueuedFrames = snapshot.enqueuedFrames
        overwrittenFrames = snapshot.overwrittenFrames
        producerLockMisses = snapshot.producerLockMisses
        producerDroppedFrames = snapshot.producerDroppedFrames
        requestedFrames = snapshot.requestedFrames
        underrunFrames = snapshot.underrunFrames
        renderLockMisses = snapshot.renderLockMisses
        contentionSilenceFrames = snapshot.contentionSilenceFrames
        overrunSilenceFrames = snapshot.overrunSilenceFrames
        resetSilenceFrames = snapshot.resetSilenceFrames
        resetDroppedFrames = snapshot.resetDroppedFrames
    }
}

public enum AudioOutputError: Error, Sendable {
    case invalidFormat, bufferUnavailable
}

// Only the main actor touches AVAudioEngine and its nodes. The lock-free ring
// accepts one emulator producer, one render callback, and clears on either thread.
public final class AudioOutput: @unchecked Sendable {
    @MainActor private let engine: AVAudioEngine
    private let ring: OpaquePointer?
    @MainActor private var source: AVAudioSourceNode?
    private let metrics: OpaquePointer?

    @MainActor public init(engine: AVAudioEngine = AVAudioEngine(),
                           collectsPerformance: Bool = EmulationPerformance.isConfigured) {
        self.engine = engine
        ring = rb_audio_ring_create(8_192)
        metrics = collectsPerformance ? rb_audio_metrics_create() : nil
    }

    deinit {
        rb_audio_ring_destroy(ring)
        rb_audio_metrics_destroy(metrics)
    }

    public var performanceCounters: AudioPerformanceCounters? {
        metrics.map { AudioPerformanceCounters(rb_audio_metrics_snapshot($0)) }
    }

    /// Reset after the previous playback session and producer have stopped.
    public func resetPerformanceCounters() {
        rb_audio_metrics_reset(metrics)
    }

    @MainActor public var volume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = newValue }
    }

    @MainActor public func start(sampleRate: Double) throws {
        guard !engine.isRunning else { return }
        guard ring != nil else { throw AudioOutputError.bufferUnavailable }
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        ) else { throw AudioOutputError.invalidFormat }
        if let source { engine.detach(source) }
        let node = makeSourceNode(format: format)
        source = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        clear()
        engine.prepare()
        try engine.start()
    }

    // Build the callback in a nonisolated scope because AVAudioEngine invokes it off-main.
    private func makeSourceNode(format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, buffers in
            self?.render(Int(frameCount), into: buffers)
            return noErr
        }
    }

    public func enqueue(_ samples: UnsafePointer<Int16>, frames: Int) {
        guard frames > 0, let ring else { return }
        let result = rb_audio_ring_write(ring, samples, frames)
        if let metrics { rb_audio_metrics_enqueue(metrics, result) }
    }

    public func clear() {
        if let ring { rb_audio_ring_clear(ring) }
    }

    @MainActor public func stop() {
        engine.stop()
        clear()
    }

    private func render(_ frames: Int, into list: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard let ring, buffers.count == 2, let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
              let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return }
        let result = rb_audio_ring_read(ring, left, right, frames)
        if let metrics { rb_audio_metrics_render(metrics, frames, result) }
    }
}
