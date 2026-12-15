import Foundation
import Testing
@testable import PolarEcgRecorder

struct H10ConnectionLifecycleTests {
    @Test func servicesMustBeReadyOnTheSelectedConnectedSensorAndStartOnlyOnce() {
        var link = H10ConnectionLifecycle()
        link.begin("AABBCCDD")
        let outcome1 = !link.request(.ecg, id: "AABBCCDD")
        #expect(outcome1)
        let outcome2 = !link.connected("11223344")
        #expect(outcome2)
        let outcome3 = link.connected("AABBCCDD")
        #expect(outcome3)
        let outcome4 = !link.connected("AABBCCDD")
        #expect(outcome4)
        let outcome5 = !link.request(.heartRate, id: "11223344")
        #expect(outcome5)
        let outcome6 = link.request(.heartRate, id: "AABBCCDD")
        #expect(outcome6)
        let outcome7 = link.request(.ecg, id: "AABBCCDD")
        #expect(outcome7)
        let outcome8 = !link.request(.ecg, id: "AABBCCDD")
        #expect(outcome8)
        let outcome9 = !link.request(.heartRate, id: "AABBCCDD")
        #expect(outcome9)
    }

    @Test func cancellingReturnsPendingTargetAndInvalidatesLateCallbacksAndAsyncWork() {
        var link = H10ConnectionLifecycle()
        link.begin("AABBCCDD")
        let previous = link.generation
        let outcome10 = link.cancel() == "AABBCCDD"
        #expect(outcome10) // ID to cancel in the SDK, even before deviceConnected.
        let outcome11 = !link.connected("AABBCCDD")
        #expect(outcome11)
        let outcome12 = !link.disconnected("AABBCCDD")
        #expect(outcome12)
        link.begin("11223344")
        let outcome13 = link.connected("11223344")
        #expect(outcome13)
        #expect(!link.accepts(id: "AABBCCDD", generation: previous))
        let outcome14 = !link.disconnected("AABBCCDD")
        #expect(outcome14)
        #expect(link.transportConnected)
    }

    @Test func reconnectInvalidatesOldStreamAndDoesNotRestartDeadlineOnDuplicateCallbacks() {
        var link = H10ConnectionLifecycle()
        link.begin("AABBCCDD")
        let outcome15 = link.connected("AABBCCDD")
        #expect(outcome15)
        let outcome16 = link.request(.ecg, id: "AABBCCDD")
        #expect(outcome16)
        let oldStream = link.generation
        let outcome17 = link.disconnected("AABBCCDD")
        #expect(outcome17)
        let reconnect = link.generation
        let outcome18 = !link.disconnected("AABBCCDD")
        #expect(outcome18)
        #expect(link.generation == reconnect)
        #expect(!link.accepts(id: "AABBCCDD", generation: oldStream))
        let outcome19 = link.connected("AABBCCDD")
        #expect(outcome19)
        let outcome20 = link.request(.ecg, id: "AABBCCDD")
        #expect(outcome20)
        let outcome21 = !link.request(.ecg, id: "AABBCCDD")
        #expect(outcome21)
        #expect(link.accepts(id: "AABBCCDD", generation: reconnect))
        #expect(!link.accepts(id: "AABBCCDD", generation: oldStream))
        _ = link.cancel()
        let outcome22 = !link.connected("AABBCCDD")
        #expect(outcome22)
    }

    @Test func discoveryDoesNotSelectOtherPolarModelsOrInvalidIDs() {
        #expect(H10Sensor.isH10(name: "Polar H10 AABBCCDD", id: "AABBCCDD"))
        #expect(H10Sensor.isH10(name: "polar h10 aabbcc", id: "aabbcc"))
        #expect(!H10Sensor.isH10(name: "Polar H9 AABBCCDD", id: "AABBCCDD"))
        #expect(!H10Sensor.isH10(name: "Polar H100 AABBCCDD", id: "AABBCCDD"))
        #expect(!H10Sensor.isH10(name: "Polar H10 AABBCCDD", id: "11223344"))
        #expect(!H10Sensor.validID(UUID().uuidString))
        #expect(!H10Sensor.validID("NOT-A-H10"))
    }
}
