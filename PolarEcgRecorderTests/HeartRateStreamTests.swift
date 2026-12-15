import PolarBleSdk
import Testing
@testable import PolarEcgRecorder

@MainActor
struct HeartRateStreamTests {
    @Test func heartRateRetriesAreBoundedAndResetOnlyAfterData() async {
        var delays: [Duration] = []
        var attempts = 0
        var gaps = 0
        var rates: [UInt8] = []
        await H10HeartRateStream.observe(isCurrent: { true }, subscribe: {
            attempts += 1
            if attempts == 1 { throw PolarErrors.notificationNotEnabled }
            let (stream, sender) = H10HeartRateStream.Stream.makeStream()
            if attempts == 3 {
                sender.yield([(74, 0, 0, [811], true, true, true)])
            } else {
                sender.yield([])
            }
            sender.finish()
            return stream
        }, receive: { rates.append(contentsOf: $0.map(\.hr)) },
           interrupted: { gaps += 1 },
           wait: { delays.append($0) })
        #expect(rates == [74])
        #expect(attempts == 6)
        #expect(gaps == 2)
        #expect(delays == [.seconds(2), .seconds(5), .seconds(2), .seconds(5), .seconds(15)])
    }

    @Test func disconnectDuringWaitPreventsAnotherSubscription() async {
        var current = true
        var attempts = 0
        await H10HeartRateStream.observe(isCurrent: { current }, subscribe: {
            attempts += 1
            throw PolarErrors.notificationNotEnabled
        }, receive: { _ in Issue.record("Unexpected reading") },
           interrupted: {}, wait: { _ in current = false })
        #expect(attempts == 1)
    }
}
