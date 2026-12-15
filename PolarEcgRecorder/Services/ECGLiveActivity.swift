import ActivityKit
import UIKit

/// ECG monitoring belongs to the app. A Live Activity can disappear at any
/// time without stopping acquisition or creating a second sensor connection.
@MainActor
final class ECGLiveActivity {
    typealias State = EcgActivityAttributes.ContentState
    private typealias Session = Activity<EcgActivityAttributes>
    private var activityID: String?
    private var lastUpdate = Date.distantPast
    private var pending: Task<Void, Never>?

    init() {
        // A terminated process cannot still have a live sensor session.
        for id in Session.activities.map(\.id) {
            Task { await Self.dismiss(id) }
        }
    }

    // ActivityKit handles aren't Sendable. Pass only IDs and immutable data to
    // ActivityKit's async operations. An old request can never affect a new ID.
    @concurrent private static func update(_ id: String, state: State, staleDate: Date) async {
        guard let session = Session.activities.first(where: { $0.id == id }) else { return }
        await session.update(ActivityContent(state: state, staleDate: staleDate))
    }

    @concurrent private static func dismiss(_ id: String) async {
        guard let session = Session.activities.first(where: { $0.id == id }) else { return }
        await session.end(nil, dismissalPolicy: .immediate)
    }

    private var interval: TimeInterval {
        let seconds = UserDefaults.standard.integer(forKey: "widgetUpdateInterval")
        return Double([5, 10, 15, 30].contains(seconds) ? seconds : 15)
    }

    func present(_ state: State, allowStart: Bool = false, throttled: Bool = false) {
        let now = Date()
        if throttled && now.timeIntervalSince(lastUpdate) < interval { return }
        let staleDate = now.addingTimeInterval(interval + 5)
        if let id = activityID, let current = Session.activities.first(where: { $0.id == id }),
           current.activityState == .active || current.activityState == .stale {
            lastUpdate = now
            let previous = pending
            pending = Task {
                await previous?.value
                await Self.update(id, state: state, staleDate: staleDate)
            }
        } else if allowStart, UIApplication.shared.applicationState == .active,
                  ActivityAuthorizationInfo().areActivitiesEnabled {
            let attributes = EcgActivityAttributes(sessionName: AppLocalization.current.text("Polar ECG"))
            let snapshot = ActivityContent(state: state, staleDate: staleDate)
            activityID = try? Session.request(attributes: attributes, content: snapshot, pushType: nil).id
            lastUpdate = now
        }
    }

    func end() {
        guard let id = activityID else { return }
        let previous = pending
        pending = nil
        activityID = nil
        Task {
            await previous?.value
            await Self.dismiss(id)
        }
    }
}
