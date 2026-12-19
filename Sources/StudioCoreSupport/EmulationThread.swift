import Dispatch
import Foundation

/// Keeps load, native callbacks, and teardown on the same OS thread.
public final class EmulationThread: @unchecked Sendable {
    public static let shared = EmulationThread()

    private typealias Job = @Sendable () -> Void
    private let condition = NSCondition()
    private var jobs: [Job] = []
    private var worker: Thread!

    private init() {
        worker = Thread { [self] in
            while true {
                // Retrieve the closure inside the pool so the thread cannot retain its captures after the job ends.
                autoreleasepool {
                    let job = nextJob()
                    job()
                }
            }
        }
        worker.name = "Handheld Studio Emulator"
        worker.qualityOfService = .userInteractive
        // Match the stack budget the cores had when they ran on the main thread.
        worker.stackSize = 8 * 1024 * 1024
        worker.start()
    }

    public func enqueue(_ job: @escaping @Sendable () -> Void) {
        condition.lock()
        jobs.append(job)
        condition.signal()
        condition.unlock()
    }

    var isCurrent: Bool { Thread.current === worker }

    public func sync<Value: Sendable>(_ job: @Sendable () -> Value) -> Value {
        if isCurrent { return job() }
        return withoutActuallyEscaping(job) { job in
            let request = SynchronousJob(job)
            enqueue { request.run() }
            return request.wait()
        }
    }

    public func command<Value: Sendable>(_ job: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            enqueue { continuation.resume(with: Result(catching: job)) }
        }
    }

    private func nextJob() -> Job {
        condition.lock()
        defer { condition.unlock() }
        while jobs.isEmpty { condition.wait() }
        return jobs.removeFirst()
    }

    private final class SynchronousJob<Value: Sendable>: @unchecked Sendable {
        private let available = DispatchSemaphore(value: 0)
        private var job: (@Sendable () -> Value)?
        private var result: Value?

        init(_ job: @escaping @Sendable () -> Value) { self.job = job }

        func run() {
            result = execute()
            available.signal()
        }

        private func execute() -> Value {
            // Release the caller's closure before its synchronous scope can end.
            defer { job = nil }
            return job!()
        }

        func wait() -> Value {
            available.wait()
            return result!
        }
    }
}

/// Emits pacing ticks away from the core thread. The worker decides whether to admit each frame.
public enum EmulationFrameTimer {
    /// The owner installs its handler and resumes the timer after storing it.
    public static func make(fps: Double, on queue: DispatchQueue) -> DispatchSourceTimer {
        let rate = fps.isFinite && (1...1000).contains(fps) ? fps : 60
        let interval = DispatchTimeInterval.nanoseconds(Int((1_000_000_000 / rate).rounded()))
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .microseconds(750))
        return timer
    }
}
