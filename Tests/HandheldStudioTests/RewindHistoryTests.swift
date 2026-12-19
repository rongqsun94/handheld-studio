import Foundation
import Testing
@testable import HandheldStudio

@Suite
struct RewindHistoryTests {
    @Test
    func samplesDSAndGBAAtTheirOwnFrameIntervals() {
        let ds = RewindHistory.samplingInterval(for: .ds)
        let gba = RewindHistory.samplingInterval(for: .gba)
        #expect((1...65).filter { RewindHistory.shouldSample(frame: $0, interval: ds) } == [30, 60])
        #expect((1...65).filter { RewindHistory.shouldSample(frame: $0, interval: gba) } == [20, 40, 60])
        #expect(!RewindHistory.shouldSample(frame: 60, interval: nil))
    }

    @Test
    func retainsTheNewest36CheckpointsAndTraversesNewestFirst() {
        var history = RewindHistory()
        for value in UInt8(1)...UInt8(37) {
            history.append(.init(state: Data([value])))
        }

        let restored = (1...36).compactMap { _ in history.popLast()?.decoded()?.first }
        #expect(restored == Array((UInt8(2)...UInt8(37)).reversed()))
        #expect(history.isEmpty)
    }

    @Test
    func byteLimitEvictsOldestAndReleasesSpaceAfterPopAndClear() {
        var history = RewindHistory(maximumBytes: 5)
        let first = Data([1, 1, 1])
        let second = Data([2, 2])
        let third = Data([3, 3])
        let fourth = Data([4, 4, 4])
        for data in [first, second, third] { history.append(.init(state: data)) }

        let newest = history.popLast()?.decoded()
        #expect(newest == third)
        history.append(.init(state: fourth))
        let atLimit = history.popLast()?.decoded()
        let retained = history.popLast()?.decoded()
        #expect(atLimit == fourth)
        #expect(retained == second)
        #expect(history.isEmpty)

        history.append(.init(state: first))
        history.append(.init(state: Data(repeating: 5, count: 6)))
        #expect(history.isEmpty)

        history.append(.init(state: first))
        history.removeAll()
        history.append(.init(state: fourth))
        history.append(.init(state: second))
        let afterClearNewest = history.popLast()?.decoded()
        let afterClearOldest = history.popLast()?.decoded()
        #expect(afterClearNewest == second)
        #expect(afterClearOldest == fourth)
        #expect(history.isEmpty)
    }

    @Test
    func compressedCheckpointsCountStoredBytesAndRestoreOriginalState() {
        let thresholdState = Data(repeating: 7, count: 1024 * 1024)
        let raw = RewindHistory.Checkpoint(state: thresholdState)
        #expect(raw.storedBytes == thresholdState.count)

        let largerState = thresholdState + Data([8])
        let packed = RewindHistory.Checkpoint(state: largerState)
        #expect(packed.storedBytes < largerState.count)
        var history = RewindHistory(maximumBytes: packed.storedBytes)
        history.append(packed)
        let restored = history.popLast()?.decoded()
        #expect(restored == largerState)
        #expect(history.isEmpty)
    }
}
