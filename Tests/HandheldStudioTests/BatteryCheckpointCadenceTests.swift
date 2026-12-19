import Dispatch
import StudioCoreSupport
import Testing

struct BatteryCheckpointCadenceTests {
    @Test func batteryCheckpointFollowsUptimeAndRestartsAfterAWrite() {
        let opened = DispatchTime(uptimeNanoseconds: 60_000_000_000)
        var cadence = BatteryCheckpointCadence(at: opened)

        #expect(!cadence.isDue(at: opened + .milliseconds(3_999)))
        #expect(cadence.isDue(at: opened + .seconds(4)))

        let flushed = opened + .seconds(19)
        cadence.restart(at: flushed)

        #expect(!cadence.isDue(at: opened))
        #expect(!cadence.isDue(at: flushed + .milliseconds(3_999)))
        #expect(cadence.isDue(at: flushed + .seconds(4)))
    }
}
