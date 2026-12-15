import Foundation
import Combine

@MainActor
final class StorageMonitoring: ObservableObject {
    static let shared = StorageMonitoring()
    @Published private(set) var lowSpace = false
    @Published private(set) var issue: String?
    private var lastCheck = Date.distantPast
    private var lastCleanup = Date.distantPast
    private let queue = DispatchQueue(label: "ecg.storage.maintenance", qos: .utility)

    func check(prepare: Bool = false) {
        let now = Date()
        guard prepare || now.timeIntervalSince(lastCheck) >= 60 else { return }
        lastCheck = now
        let maintain = prepare || now.timeIntervalSince(lastCleanup) >= 3600
        if maintain { lastCleanup = now }
        queue.async {
            let directory = PrivateFiles.root
            var failure: String?
            do {
                if prepare { try PrivateFiles.prepareExistingFiles() }
                if maintain {
                    let days = UserDefaults.standard.integer(forKey: "retentionDays")
                    try StorageManager.shared.removeExpired(days: days)
                }
            } catch { failure = error.localizedDescription }
            let low = PrivateFiles.availableBytes(at: directory).map { $0 < StorageUsage.lowSpaceLimit } ?? false
            let errorMessage = failure
            Task { @MainActor in
                self.lowSpace = low
                if maintain { self.issue = errorMessage }
            }
        }
    }
}
