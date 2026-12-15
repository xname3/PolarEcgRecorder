import Foundation
import UserNotifications

/// Only an active-session marker and the last recording file name are persisted.
/// A preview-only session has no file. An unrelated old recording is never used.
@MainActor
final class H10MonitoringMarker {
    private let directory: URL
    private var url: URL { directory.appendingPathComponent(".h10-monitoring") }
    private var lastFileName: String?

    init(directory: URL = PrivateFiles.root) {
        self.directory = directory
    }

    func update(recording: URL?) {
        let name = recording?.lastPathComponent ?? lastFileName ?? ""
        guard name != lastFileName else { return }
        do {
            try PrivateFiles.prepareDirectory(directory)
            try Data(name.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try PrivateFiles.protect(url)
            lastFileName = name
        } catch {
            // A marker is optional. Acquisition and event capture still work.
            lastFileName = nil
        }
    }

    func clear() {
        lastFileName = nil
        try? FileManager.default.removeItem(at: url)
    }

    func previousInterruption() -> LocalizedMessage? {
        guard let name = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        defer { clear() }
        let message = LocalizedMessage("Monitoring stopped when the app closed. Reconnect your H10 to resume.")
        guard name.hasPrefix("ECG_"), name.hasSuffix(".csv"), !name.contains("/"),
              let time = lastSavedTime(in: directory.appendingPathComponent(name)) else { return message }
        let date = time.formatted(date: .abbreviated, time: .standard)
        return message + LocalizedMessage(" Last saved ECG sample at \(date).")
    }

    /// Read a bounded tail, even for an overnight recording. Skip any unfinished row.
    private func lastSavedTime(in url: URL) -> Date? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd() else { return nil }
        let offset = size > 1024 ? size - 1024 : 0
        do {
            try file.seek(toOffset: offset)
            guard let data = try file.read(upToCount: 1024) else { return nil }
            let rows = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            guard let line = rows.dropFirst().dropLast().last,
                  let value = line.split(separator: ",").first, let milliseconds = UInt64(value) else { return nil }
            return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        } catch {
            return nil
        }
    }
}

@MainActor
final class H10InterruptionAlert {
    private var requestID: String?
    private let center = UNUserNotificationCenter.current()
    private let identifierPrefix = "h10.gap."

    init() {
        // A terminated process cannot cancel its request. Never cancel a new
        // interruption if the system returns the pending list after startup.
        Task {
            let pending = await center.pendingNotificationRequests()
            let abandoned = pending.map(\.identifier).filter {
                $0.hasPrefix(identifierPrefix) && $0 != requestID
            }
            if !abandoned.isEmpty { center.removePendingNotificationRequests(withIdentifiers: abandoned) }
        }
    }

    func schedule(for recovery: H10Recovery) {
        guard UserDefaults.standard.bool(forKey: H10RecoveryPolicy.alertKey), requestID == nil else { return }
        let identifier = identifierPrefix + recovery.id.uuidString
        requestID = identifier
        let content = UNMutableNotificationContent()
        content.title = AppLocalization.current.text("ECG interrupted")
        content.body = AppLocalization.current.text("No fresh ECG for 30 seconds. Check your strap and keep your iPhone nearby.")
        content.sound = .default
        let remaining = ContinuousClock.now.duration(to: recovery.started + .seconds(30))
        let delay = max(1, TimeInterval(remaining.components.seconds) + TimeInterval(remaining.components.attoseconds) / 1e18)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        // A recovery can race the asynchronous insertion. Recheck after it finishes.
        Task {
            guard requestID == identifier else { return }
            try? await center.add(request)
            if requestID != identifier {
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
            }
        }
    }

    func cancel() {
        guard let requestID else { return }
        self.requestID = nil
        center.removePendingNotificationRequests(withIdentifiers: [requestID])
    }
}
