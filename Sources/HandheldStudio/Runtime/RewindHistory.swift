import Foundation

struct RewindHistory {
    struct Checkpoint: Sendable {
        private let data: Data
        private let compressed: Bool

        init(state: Data) {
            let packed = state.count > 1024 * 1024 ? try? (state as NSData).compressed(using: .lz4) : nil
            data = (packed as Data?) ?? state
            compressed = packed != nil
        }

        var storedBytes: Int { data.count }

        func decoded() -> Data? {
            compressed ? (try? (data as NSData).decompressed(using: .lz4)) as Data? : data
        }
    }

    private let maximumCheckpoints: Int
    private let maximumBytes: Int
    private var checkpoints: [Checkpoint] = []
    private var storedBytes = 0

    init(maximumCheckpoints: Int = 36, maximumBytes: Int = 64 * 1024 * 1024) {
        precondition(maximumCheckpoints >= 0 && maximumBytes >= 0)
        self.maximumCheckpoints = maximumCheckpoints
        self.maximumBytes = maximumBytes
    }

    static func samplingInterval(for platform: Platform?) -> Int {
        platform == .ds ? 30 : 20
    }

    static func shouldSample(frame: Int, interval: Int?) -> Bool {
        guard let interval else { return false }
        return frame.isMultiple(of: interval)
    }

    var isEmpty: Bool { checkpoints.isEmpty }
    var latest: Checkpoint? { checkpoints.last }

    mutating func append(_ checkpoint: Checkpoint) {
        checkpoints.append(checkpoint)
        storedBytes += checkpoint.storedBytes
        while checkpoints.count > maximumCheckpoints || storedBytes > maximumBytes {
            storedBytes -= checkpoints.removeFirst().storedBytes
        }
    }

    mutating func popLast() -> Checkpoint? {
        guard let checkpoint = checkpoints.popLast() else { return nil }
        storedBytes -= checkpoint.storedBytes
        return checkpoint
    }

    mutating func removeAll() {
        checkpoints.removeAll()
        storedBytes = 0
    }
}
