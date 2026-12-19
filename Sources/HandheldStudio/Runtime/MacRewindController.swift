import Combine

/// Holds the desktop rewind history and tracks the cadence of playback while rewind is held.
@MainActor
final class MacRewindController: ObservableObject {
    @Published private(set) var isHeld = false
    @Published private(set) var stepInProgress = false
    @Published private(set) var historyAvailable = false
    private(set) var hasRequestedStep = false
    private var history = RewindHistory()
    private var heldTicks = 0

    func requestStep() -> Bool {
        guard historyAvailable, !isHeld, !stepInProgress else { return false }
        hasRequestedStep = true
        stepInProgress = true
        return true
    }

    func takeRequestedStep(enabled: Bool) -> RewindHistory.Checkpoint? {
        hasRequestedStep = false
        guard enabled, let checkpoint = history.latest else {
            stepInProgress = false
            return nil
        }
        return checkpoint
    }

    @discardableResult
    func beginHeld() -> Bool {
        guard !isHeld else { return false }
        isHeld = true
        return true
    }

    func advanceHeld() -> RewindHistory.Checkpoint? {
        heldTicks += 1
        return heldTicks % 6 == 1 ? history.latest : nil
    }

    @discardableResult
    func endHeld() -> Bool {
        guard isHeld else { return false }
        isHeld = false
        heldTicks = 0
        return true
    }

    func cancelRequest(workerHasRewind: Bool) {
        hasRequestedStep = false
        if !workerHasRewind, stepInProgress { stepInProgress = false }
    }

    func didSubmitStep() {
        stepInProgress = true
    }

    func finishStep(_ result: MacFrameWorker.RewindDelivery) {
        stepInProgress = false
        if case .cancelled = result { return }
        _ = history.popLast()
        if history.isEmpty { historyAvailable = false }
    }

    func append(_ point: RewindHistory.Checkpoint) {
        history.append(point)
        if historyAvailable != !history.isEmpty { historyAvailable = !history.isEmpty }
    }

    func removeAll() {
        history.removeAll()
        historyAvailable = false
    }
}
