import Foundation
import StudioCoreSupport

/// A battery checkpoint executes on the same worker as the core. A foreground save
/// operation drains it first so imports and close never race an older disk write.
final class MacBatteryCheckpoint: @unchecked Sendable {
    struct Plan: Sendable {
        let targets: [BatterySaveStore.MemoryTarget]
        let previous: [UInt32: Data]
        let gbaClocks: BatterySaveStore.GBAClockStorage

        func write(from core: OpaquePointer, performance: EmulationPerformance?) -> Outcome {
            let start = performance.map { _ in DispatchTime.now().uptimeNanoseconds }
            defer { if let start { performance?.record(.saveIO, since: start) } }
            var store = BatterySaveStore(lastWritten: previous)
            let failure = store.checkpointFailure(from: core, targets: targets, gbaClocks: gbaClocks)
            return .init(written: store.lastWritten, error: failure)
        }
    }

    struct Outcome: Sendable {
        let written: [UInt32: Data]
        let error: BatterySaveStore.WriteFailure?
    }

    private let lock = NSLock()
    private var outcome: Outcome?

    init(session: MacCoreSession, plan: Plan, performance: EmulationPerformance?) {
        session.perform { [self] core in
            let result = plan.write(from: core, performance: performance)
            lock.withLock { outcome = result }
        }
    }

    var result: Outcome? { lock.withLock { outcome } }
}
