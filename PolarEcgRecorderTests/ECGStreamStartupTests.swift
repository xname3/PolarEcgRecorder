import Foundation
import PolarBleSdk
import Testing
@testable import PolarEcgRecorder

@MainActor
struct ECGStreamStartupTests {
    @Test func earlyHRReadinessWaitsForECGNotifications() async throws {
        var requests = 0
        var waits = 0
        let rate = try await ECGStreamStartup.settings(isCurrent: { true }, request: {
            requests += 1
            if requests < 3 { throw PolarErrors.notificationNotEnabled }
            return 130
        }, wait: { waits += 1 })
        #expect(rate == 130)
        #expect(requests == 3 && waits == 2)
    }

    @Test func permanentReadinessFailureIsBoundedAndOtherErrorsAreNotRetried() async {
        var requests = 0
        do {
            let _: Int = try await ECGStreamStartup.settings(attemptLimit: 3, isCurrent: { true }, request: {
                requests += 1
                throw PolarErrors.notificationNotEnabled
            }, wait: {})
            Issue.record("Expected readiness failure")
        } catch {
            guard case PolarErrors.notificationNotEnabled = error else { Issue.record("Unexpected error: \(error)"); return }
        }
        #expect(requests == 3)
        requests = 0
        do {
            let _: Int = try await ECGStreamStartup.settings(isCurrent: { true }, request: {
                requests += 1
                throw PolarErrors.deviceError(description: "rejected settings")
            }, wait: { Issue.record("Must not retry a device rejection") })
            Issue.record("Expected device error")
        } catch {
            guard case PolarErrors.deviceError(let detail) = error else { Issue.record("Unexpected error: \(error)"); return }
            #expect(detail == "rejected settings")
        }
        #expect(requests == 1)
    }

    @Test func disconnectOrNewConnectionDuringWaitPreventsAnotherRequest() async {
        var current = true
        var requests = 0
        do {
            let _: Int = try await ECGStreamStartup.settings(isCurrent: { current }, request: {
                requests += 1
                throw PolarErrors.notificationNotEnabled
            }, wait: { current = false })
            Issue.record("Expected cancellation")
        } catch { #expect(error is CancellationError) }
        #expect(requests == 1)
    }

    @Test func staleSuccessfulResponseCannotStartMeasurement() async {
        var current = true
        do {
            let _: Int = try await ECGStreamStartup.settings(isCurrent: { current }, request: {
                current = false
                return 130
            }, wait: {})
            Issue.record("Expected cancellation")
        } catch { #expect(error is CancellationError) }
    }

    @Test func taskCancellationDuringWaitStopsStartup() async {
        let task = Task {
            try await ECGStreamStartup.settings(isCurrent: { true }, request: { () throws -> Int in
                throw PolarErrors.notificationNotEnabled
            }, wait: { throw CancellationError() })
        }
        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch { #expect(error is CancellationError) }
    }

    @Test func notificationReadinessUsesTheTypedSDKErrorAndLocalizedGuidance() {
        let message = ECGStreamStartup.failureMessage(PolarErrors.notificationNotEnabled, receivedSamples: false)
        #expect(message.text(using: AppLocalization(language: "sk")).contains("kanál na prenos EKG"))
        #expect(message.text(using: AppLocalization(language: "en")).contains("ECG data channel"))
        let unrelated = ECGStreamStartup.failureMessage(NSError(domain: "unrelated", code: 8), receivedSamples: false)
        #expect(!unrelated.text(using: AppLocalization(language: "en")).contains("ECG data channel"))
        let detail = ECGStreamStartup.failureMessage(PolarErrors.deviceError(description: "rejected settings"), receivedSamples: false)
        #expect(detail.text(using: AppLocalization(language: "en")).contains("rejected settings"))
    }
}
