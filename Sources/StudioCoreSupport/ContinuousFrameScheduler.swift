import Foundation

/// Admits one continuous frame job at a time on the native core's FIFO thread.
package final class ContinuousFrameScheduler<State: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let thread = EmulationThread.shared
    private var state: State
    private var pending = false

    package init(_ state: State) {
        self.state = state
    }

    package var hasPendingFrame: Bool { lock.withLock { pending } }

    package func withState<Value>(_ update: (inout State) -> Value) -> Value {
        lock.withLock { update(&state) }
    }

    package func retire(_ update: (inout State) -> Void) -> Bool {
        lock.withLock {
            update(&state)
            return pending
        }
    }

    package func enqueue<Request: Sendable>(_ request: (State) -> Request?,
                                             perform: @escaping @Sendable (Request) -> Void) {
        lock.withLock {
            guard !pending, let accepted = request(state) else { return }
            pending = true
            // Reserve and enqueue together so a retirement command cannot overtake this job.
            thread.enqueue { [self] in
                defer { lock.withLock { pending = false } }
                perform(accepted)
            }
        }
    }

    /// Call after retiring the active generation.
    package func waitForAcceptedFrame() {
        thread.sync {}
    }
}
