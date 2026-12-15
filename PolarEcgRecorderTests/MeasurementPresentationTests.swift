import Foundation
import Testing
@testable import PolarEcgRecorder

@MainActor
struct MeasurementPresentationTests {
    @Test func rrVariabilityRequiresThirtySecondsAndDistinguishesZeroFromUnavailable() {
        #expect(RRVariability.rmssd(Array(repeating: 1000, count: 29)) == nil)
        #expect(RRVariability.rmssd(Array(repeating: 1000, count: 30)) == 0)
        #expect(RRVariability.rmssd(Array(repeating: 300, count: 100)) == 0)
        #expect(RRVariability.rmssd(Array(repeating: 2000, count: 15)) == 0)
        let alternating = (0..<30).map { $0.isMultiple(of: 2) ? 990 : 1010 }
        #expect(RRVariability.rmssd(alternating) == 20)
    }

    @Test func withholdsAnEntireQuestionableWindowWithoutReplacingIntervals() {
        let steady = Array(repeating: 1000, count: 30)
        for outlier in [0, -1, 299, 2001, Int.min, Int.max, 799, 1201] {
            #expect(RRVariability.rmssd(steady + [outlier]) == nil)
        }
        #expect(RRVariability.rmssd(steady + [1200]) != nil)
        #expect(RRVariability.rmssd([3000] + steady) == 0)
    }

    @Test func staleHeartRateAndMissingRRDoNotRetainLiveValues() {
        let manager = PolarManager.shared
        let now = Date()
        defer { manager.expireMetrics(at: now.addingTimeInterval(100)) }
        manager.updateHeartMetrics(hr: 60, rrs: Array(repeating: 1000, count: 30), contact: true, at: now)
        #expect(manager.rmssdAvailable && manager.currentRMSSD == 0)
        manager.updateHeartMetrics(hr: 65, rrs: [], contact: true, at: now.addingTimeInterval(4))
        manager.expireMetrics(at: now.addingTimeInterval(6))
        #expect(manager.currentHR == 65)
        #expect(!manager.rmssdAvailable && manager.lastRRInterval == 0)
        manager.expireMetrics(at: now.addingTimeInterval(10))
        #expect(manager.currentHR == 0)
        let intervals = [850, 860, 850, 860, 850]
        let lost = manager.updateHeartMetrics(hr: 70, rrs: intervals, contact: false, at: now.addingTimeInterval(11))
        #expect(manager.sensorContact == false && manager.currentHR == 0 && !manager.rmssdAvailable)
        #expect(lost.bpm == 70 && lost.rrIntervals == intervals && lost.rmssd == nil && lost.contact == .lost)
        let unknown = manager.updateHeartMetrics(hr: 68, rrs: [882], contact: nil, at: now.addingTimeInterval(12))
        #expect(unknown.contact == .unknown && manager.currentHR == 68 && manager.rrWindowCount == 1)
    }
}
