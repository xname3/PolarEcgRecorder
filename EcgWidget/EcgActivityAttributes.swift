import ActivityKit
import Foundation

// Shared value types cross ActivityKit's concurrent update/end boundary.
// Keep their conformances independent of the app's default MainActor isolation.
nonisolated struct EcgActivityAttributes: ActivityAttributes, Sendable {
    public nonisolated struct ContentState: Codable, Hashable, Sendable {
        var isEventRecording: Bool
        var currentHR: Int
        var recordingStatus: String
        var canMarkEvent: Bool
        var languageCode: String
    }
    
    var sessionName: String
}
