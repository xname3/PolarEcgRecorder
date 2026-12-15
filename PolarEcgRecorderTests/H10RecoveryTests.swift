import Foundation
import Testing
@testable import PolarEcgRecorder

struct H10RecoveryTests {
    let start = ContinuousClock.now
    let policy = H10RecoveryPolicy(retrySeconds: 30, windowMinutes: 15)

    @Test func staleECGIsUnavailableAtTheFiveSecondBoundaryEvenIfHRIsLive() {
        var watchdog = H10SignalWatchdog()
        var mapper = ECGTimestampMapper()
        let frame: [UInt64] = [1_000_000_000, 1_008_000_000]
        let now = Date()
        #expect(!watchdog.isFresh(at: start))
        if mapper.admit(frame, receivedAt: now, previousStreamEnd: nil) != nil {
            watchdog.receive(at: start)
        }
        for seconds in 1...5 {
            if mapper.admit(frame, receivedAt: now.addingTimeInterval(Double(seconds)), previousStreamEnd: nil) != nil {
                watchdog.receive(at: start + .seconds(seconds))
            }
        }
        #expect(watchdog.isFresh(at: start + .milliseconds(4_999)))
        #expect(!watchdog.isFresh(at: start + .milliseconds(5_000)))
        #expect(watchdog.lastPacket == start)
    }

    @Test func attemptsAreSpacedAndTheDeadlineIsExclusive() {
        var session = H10Recovery(sensorID: "ABCD1234", started: start, policy: policy)
        var attempted: [Int] = []
        for elapsed in 0..<900 {
            if session.advance(at: start + .seconds(elapsed), canConnect: true) == .connect {
                attempted.append(elapsed)
            }
        }
        #expect(attempted == Array(stride(from: 0, to: 900, by: 30)))
        let expiry = session.advance(at: start + .seconds(900), canConnect: true)
        #expect(expiry == .expire)
    }

    @Test func pendingAndDelayedAttemptsDoNotMultiplyOrResetTheWindow() {
        var session = H10Recovery(sensorID: "ABCD1234", started: start, policy: policy)
        let initial = session.advance(at: start, canConnect: true)
        let pending = session.advance(at: start + .seconds(31), canConnect: false)
        let wake = session.advance(at: start + .seconds(837), canConnect: true)
        let duplicate = session.advance(at: start + .seconds(837), canConnect: true)
        let radioOnly = session.advance(at: start + .seconds(899), canConnect: false)
        let expired = session.advance(at: start + .seconds(935), canConnect: true)
        #expect(initial == .connect)
        #expect(pending == .wait(until: session.deadline))
        #expect(wake == .connect)
        #expect(duplicate == .wait(until: start + .seconds(867)))
        #expect(radioOnly == .wait(until: start + .seconds(900)))
        #expect(expired == .expire)
    }

    @Test func settingsBoundEvenCorruptDefaultsAndSnapshotPolicy() throws {
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        #expect(H10RecoveryPolicy(defaults: defaults) == policy)
        defaults.set(1, forKey: H10RecoveryPolicy.retryKey)
        defaults.set(481, forKey: H10RecoveryPolicy.windowKey)
        let bounded = H10RecoveryPolicy(defaults: defaults)
        #expect(bounded.interval == .seconds(15))
        #expect(bounded.window == .seconds(28_800))
        var session = H10Recovery(sensorID: "ABCD1234", started: start, policy: bounded)
        defaults.set(5, forKey: H10RecoveryPolicy.windowKey)
        let expired = session.advance(at: start + .seconds(28_800), canConnect: false)
        #expect(session.deadline == start + .seconds(28_800))
        #expect(expired == .expire)
    }

    @Test func staleFramesCannotRefreshECGOrMoveTimeAnchor() {
        let now = Date(timeIntervalSince1970: 1_000)
        var mapper = ECGTimestampMapper()
        let ticks: [UInt64] = [1_000_000_000, 1_008_000_000]
        let accepted = mapper.admit(ticks, receivedAt: now, previousStreamEnd: nil)
        let replay = mapper.admit(ticks, receivedAt: now, previousStreamEnd: nil)
        let delayed = mapper.admit([1_016_000_000, 1_024_000_000], receivedAt: now.addingTimeInterval(6), previousStreamEnd: nil)
        let unordered = mapper.admit([1_032_000_000, 1_032_000_000], receivedAt: now, previousStreamEnd: nil)
        let fresh = mapper.admit([1_016_000_000, 1_024_000_000], receivedAt: now.addingTimeInterval(0.5), previousStreamEnd: nil)
        #expect(accepted == [999_992, 1_000_000])
        #expect(replay == nil)
        #expect(delayed == nil)
        #expect(unordered == nil)
        #expect(fresh == [1_000_008, 1_000_016])
    }

    @Test func replayAfterReconnectCannotEndGapAndRestartedStrapNeedsProgress() {
        let now = Date(timeIntervalSince1970: 1_000)
        var mapper = ECGTimestampMapper()
        let previous: UInt64 = 1_008_000_000
        let replay = mapper.admit([1_000_000_000, previous], receivedAt: now, previousStreamEnd: previous)
        let first = mapper.admit([0, 8_000_000], receivedAt: now, previousStreamEnd: previous)
        let second = mapper.admit([16_000_000, 24_000_000], receivedAt: now, previousStreamEnd: previous)
        #expect(replay == nil)
        #expect(first == nil)
        #expect(second == [999_992, 1_000_000])
    }
}
