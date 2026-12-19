import Dispatch

/// Schedules battery writes on uptime so changes to the system clock cannot delay them.
package struct BatteryCheckpointCadence: Sendable {
    private static let interval: DispatchTimeInterval = .seconds(4)
    private var nextCheckpoint: DispatchTime

    package init(at now: DispatchTime = .now()) {
        nextCheckpoint = now + Self.interval
    }

    package func isDue(at now: DispatchTime = .now()) -> Bool {
        now >= nextCheckpoint
    }

    package mutating func restart(at now: DispatchTime = .now()) {
        self = Self(at: now)
    }
}
