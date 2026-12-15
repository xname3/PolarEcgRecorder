import AppIntents
import Foundation

/// Included in both targets. LiveActivityIntent executes in the app process.
struct MarkEventIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Mark Event"

    @MainActor
    func perform() async throws -> some IntentResult {
        guard try saveEvent() else { throw MarkEventError.unavailable }
        return .result()
    }

    @MainActor
    private func saveEvent() throws -> Bool {
        #if ECG_WIDGET_EXTENSION
        // The extension supplies metadata; acquisition state belongs to the app.
        throw MarkEventError.unavailable
        #else
        return PolarManager.shared.markEvent()
        #endif
    }
}

private enum MarkEventError: LocalizedError {
    case unavailable
    var errorDescription: String? {
        AppLocalization.current.text("The event was not saved. Open the app and check the H10 connection and ECG recording status.")
    }
}
