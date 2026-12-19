import Foundation
import StudioCoreSupport

/// Schedules desktop checkpoints and tracks the last save confirmed by the core's worker.
struct MacBatterySession {
    var lastWritten: [UInt32: Data] = [:]
    var incompatible = Set<UInt32>()
    private(set) var targets: [BatterySaveStore.MemoryTarget] = []
    private var cadence = BatteryCheckpointCadence()
    private var isGameBoyAdvance = false
    private var importedClocks: [UInt32: BatterySaveStore.ImportedGBAClock] = [:]
    private var checkpoint: MacBatteryCheckpoint?

    mutating func start(targets: [BatterySaveStore.MemoryTarget], previous: [UInt32: Data],
                        isGameBoyAdvance: Bool, at now: DispatchTime = .now()) {
        self.targets = targets
        self.isGameBoyAdvance = isGameBoyAdvance
        lastWritten = previous
        cadence.restart(at: now)
    }

    mutating func updateGBAClock(_ bytes: Data?, id: UInt32, in session: MacCoreSession,
                                 preserveUnrecognized: Bool = true, resetMissing: Bool = false) {
        let loaded = session.access {
            BatterySaveStore.restoreGBAClock(bytes, id: id, into: $0, resetMissing: resetMissing)
        }
        rememberGBAClock(bytes, id: id, loaded: loaded, preserveUnrecognized: preserveUnrecognized)
    }

    mutating func rememberGBAClock(_ bytes: Data?, id: UInt32, loaded: Bool, preserveUnrecognized: Bool = true) {
        importedClocks[id] = loaded || preserveUnrecognized ? bytes.map { .init(bytes: $0, loaded: loaded) } : nil
    }

    mutating func receive(waitingFor session: MacCoreSession? = nil) -> BatterySaveStore.WriteFailure? {
        guard let checkpoint else { return nil }
        if checkpoint.result == nil, let session { session.access { _ in () } }
        guard let result = checkpoint.result else { return nil }
        self.checkpoint = nil
        lastWritten = result.written
        return result.error
    }

    mutating func flush(in session: MacCoreSession, performance: EmulationPerformance?) throws {
        let plan = self.plan
        let result = session.access { plan.write(from: $0, performance: performance) }
        try acceptFlush(result)
    }

    mutating func acceptFlush(_ result: MacBatteryCheckpoint.Outcome, at now: DispatchTime = .now()) throws {
        lastWritten = result.written
        if let error = result.error { throw error }
        cadence.restart(at: now)
    }

    mutating func scheduleIfDue(in session: MacCoreSession, at now: DispatchTime = .now(),
                                performance: EmulationPerformance?) {
        guard checkpoint == nil, cadence.isDue(at: now) else { return }
        let plan = self.plan
        if !plan.targets.isEmpty {
            checkpoint = MacBatteryCheckpoint(session: session, plan: plan, performance: performance)
        }
        cadence.restart(at: now)
    }

    var plan: MacBatteryCheckpoint.Plan {
        .init(targets: targets.filter { !incompatible.contains($0.id) }, previous: lastWritten,
              gbaClocks: isGameBoyAdvance ? .embedded(importedClocks) : .none)
    }
}
