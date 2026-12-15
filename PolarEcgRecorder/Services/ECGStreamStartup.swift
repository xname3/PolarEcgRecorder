import Foundation
import PolarBleSdk

@MainActor
enum ECGStreamStartup {
    // SDK 9.1.0 reports online streaming ready when HR OR PMD is ready.
    // Querying ECG settings checks the actual PMD notification channels.
    // Retry only that read-only readiness failure, never a measurement start.
    static func settings<Value>(
        attemptLimit: Int = 40,
        isCurrent: @MainActor () -> Bool,
        request: @MainActor () async throws -> Value,
        wait: @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(250)) }
    ) async throws -> Value {
        for attempt in 0..<max(1, attemptLimit) {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            do {
                let value = try await request()
                try Task.checkCancellation()
                guard isCurrent() else { throw CancellationError() }
                return value
            } catch PolarErrors.notificationNotEnabled {
                guard attempt + 1 < attemptLimit else { throw PolarErrors.notificationNotEnabled }
                try Task.checkCancellation()
                guard isCurrent() else { throw CancellationError() }
                try await wait()
            }
        }
        throw PolarErrors.notificationNotEnabled
    }

    static func failureMessage(_ error: Error, receivedSamples: Bool) -> LocalizedMessage {
        if case PolarErrors.notificationNotEnabled = error {
            return LocalizedMessage("The H10 connected, but its ECG data channel is not ready. Disconnect the sensor and try again. If this repeats, close other sensor apps and check H10 firmware in Polar Flow.")
        }
        // Preserve associated SDK details. The Swift enum's bridged NSError
        // code can change as new SDK error cases are added.
        let detail = String(describing: error)
        return receivedSamples
            ? LocalizedMessage("ECG stream stopped: \(detail)")
            : LocalizedMessage("ECG could not start: \(detail)")
    }
}
