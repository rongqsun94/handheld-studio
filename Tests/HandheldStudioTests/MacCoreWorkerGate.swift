import Foundation
import Testing
@testable import HandheldStudio

/// Holds the real Mac core queue ahead of a production command.
final class MacCoreWorkerGate: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var entered = false
    private var finished = false

    init(holdsQueue: Bool = true) {
        if holdsQueue {
            Task.detached { [self] in
                _ = try? MacCoreSession.open { [self] _ in
                    hold()
                    return nil
                }
            }
        }
    }

    func hold() {
        let enteredForFirstTime = lock.withLock {
            guard !entered else { return false }
            entered = true
            return true
        }
        guard enteredForFirstTime else { return }
        // Release a blocked MainActor eventually so a regression fails the observation instead of hanging the suite.
        _ = semaphore.wait(timeout: .now() + .seconds(3))
        lock.withLock { finished = true }
    }

    var isHoldingWorker: Bool { lock.withLock { entered && !finished } }

    @MainActor
    func waitUntilHeld() async throws {
        try await waitForMacCoreTestCondition("The Mac core queue did not enter the test gate") {
            isHoldingWorker
        }
    }

    func release() { semaphore.signal() }
}

@MainActor
func waitForMacCoreTestCondition(_ message: String, timeout: Duration = .seconds(2),
                                 until ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !ready() && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(ready(), Comment(rawValue: message))
}

@MainActor
final class MainRunLoopProbe {
    private(set) var ticks = 0
    private var timer: Timer?

    init() {
        let timer = Timer(timeInterval: 0.01, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.ticks += 1 }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() { timer?.invalidate() }
}
