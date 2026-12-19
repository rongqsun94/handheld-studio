import Darwin
import Dispatch
import RetroBridge
import Testing

struct AudioRingTests {
    @Test
    func overflowRetainsNewestStereoFramesAcrossWrap() throws {
        let ring = try TestAudioRing(capacity: 4)
        _ = ring.enqueue([1, -1, 2, -2, 3, -3])
        #expect(ring.render(1).left == [1.0 / 32_768])

        let write = ring.enqueue([4, -4, 5, -5, 6, -6, 32_767, -32_768])
        #expect(write.publishedFrames == 4)
        #expect(write.overwrittenFrames == 2)
        let read = ring.render(6)
        #expect(read.left == [4, 5, 6, 32_767, 0, 0].map { Float($0) / 32_768 })
        #expect(read.right == [-4, -5, -6, -32_768, 0, 0].map { Float($0) / 32_768 })
        #expect(read.result.underrunFrames == 2)
        #expect(read.result.overrunSilenceFrames == 0)
    }

    @Test
    func clearExcludesOldFramesAndNextWriteUsesTheWholeRing() throws {
        let ring = try TestAudioRing(capacity: 2)
        _ = ring.enqueue([1, -1, 2, -2])
        ring.clear()
        ring.clear()
        let silent = ring.render(2)
        #expect(silent.result.underrunFrames == 2)
        #expect(silent.left == [0, 0])
        #expect(silent.right == [0, 0])

        let write = ring.enqueue([3, -3, 4, -4])
        #expect(write.overwrittenFrames == 0)
        let current = ring.render(2)
        #expect(current.left == [3.0 / 32_768, 4.0 / 32_768])
        #expect(current.right == [-3.0 / 32_768, -4.0 / 32_768])
    }

    @Test
    func concurrentClearsAndOverflowsPreserveSequenceAndStereoPairs() throws {
        let ring = try TestAudioRing(capacity: 16)
        let gate = DispatchSemaphore(value: 0)
        let work = DispatchGroup()
        DispatchQueue.global().async(group: work) {
            gate.wait()
            for batch in 0..<900 {
                let samples = (1...24).flatMap { index -> [Int16] in
                    let value = Int16(batch * 24 + index)
                    return [value, -value]
                }
                ring.clear()
                _ = ring.enqueue(samples)
                if batch.isMultiple(of: 10) { sched_yield() }
            }
        }
        DispatchQueue.global().async(group: work) {
            gate.wait()
            for _ in 0..<2_000 {
                ring.clear()
                sched_yield()
            }
        }
        gate.signal()
        gate.signal()

        var coherent = true
        var last: Float = 0
        for _ in 0..<3_000 {
            let read = ring.render(12)
            var generationInBlock: Int?
            for (left, right) in zip(read.left, read.right) {
                if left != -right { coherent = false }
                if left == 0 { continue }
                if left <= last { coherent = false }
                last = left
                // The producer clears before each block of 24 one-based sample IDs.
                let generation = (Int(left * 32_768) - 1) / 24
                if let generationInBlock, generationInBlock != generation { coherent = false }
                generationInBlock = generation
            }
            sched_yield()
        }
        try #require(work.wait(timeout: .now() + 10) == .success)
        #expect(coherent)

        ring.clear()
        #expect(ring.render(12).left == Array(repeating: 0, count: 12))
        _ = ring.enqueue([30_000, -30_000])
        #expect(ring.render(1).left == [30_000.0 / 32_768])
    }
}

// Stress tests deliberately use exactly one writer and one reader. A third queue clears the ring.
private final class TestAudioRing: @unchecked Sendable {
    private let pointer: OpaquePointer

    init(capacity: Int) throws {
        pointer = try #require(rb_audio_ring_create(capacity))
    }

    deinit { rb_audio_ring_destroy(pointer) }

    func enqueue(_ samples: [Int16]) -> RBAudioRingWrite {
        samples.withUnsafeBufferPointer { rb_audio_ring_write(pointer, $0.baseAddress, $0.count / 2) }
    }

    func render(_ frames: Int) -> (left: [Float], right: [Float], result: RBAudioRingRead) {
        var left = [Float](repeating: 0, count: frames)
        var right = left
        let result = rb_audio_ring_read(pointer, &left, &right, frames)
        return (left, right, result)
    }

    func clear() { rb_audio_ring_clear(pointer) }
}
