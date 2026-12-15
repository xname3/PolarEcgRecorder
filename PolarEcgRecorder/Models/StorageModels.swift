import Foundation

// MARK: - Session Group (ECG + HR + HRV file triplet)
nonisolated public struct SessionGroup: Identifiable, Sendable {
    public var id: String { sessionKey }
    public let sessionKey: String          // "2025-01-15_14-30-00"
    public var ecgURL: URL?
    public var hrURL:  URL?
    public var hrvURL: URL?
    public var eventURL: URL?

    public init(sessionKey: String, ecgURL: URL? = nil, hrURL: URL? = nil, hrvURL: URL? = nil, eventURL: URL? = nil) {
        self.sessionKey = sessionKey
        self.ecgURL = ecgURL
        self.hrURL = hrURL
        self.hrvURL = hrvURL
        self.eventURL = eventURL
    }

    public var allURLs: [URL] { [ecgURL, hrURL, hrvURL, eventURL].compactMap { $0 } }

    public var partNumber: Int? {
        guard let range = sessionKey.range(of: "_part", options: .backwards),
              let number = Int(sessionKey[range.upperBound...]), number > 0 else { return nil }
        return number
    }

    public var recordingRootKey: String {
        guard partNumber != nil, let range = sessionKey.range(of: "_part", options: .backwards) else { return sessionKey }
        return String(sessionKey[..<range.lowerBound])
    }

    public var isEventClip: Bool { recordingRootKey.split(separator: "_").contains("event") }

    public var sessionDate: Date {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        f.timeZone = TimeZone(secondsFromGMT: 0)
        let start = f.date(from: String(sessionKey.prefix(19))) ?? .distantPast
        return start.addingTimeInterval(Double((partNumber ?? 1) - 1) * RecordingPolicy.continuousPartSeconds)
    }

    public var displayName: String { displayName(in: .current) }

    func displayName(in language: AppLocalization) -> String {
        let f = DateFormatter(); f.locale = language.locale; f.dateStyle = .medium; f.timeStyle = .medium
        let date = f.string(from: sessionDate)
        if isEventClip { return language.text("\(date) · Event clip") }
        if let part = partNumber { return language.text("\(date) · Part \(part)") }
        return date
    }

    public var totalSizeString: String { PrivateFiles.format(allURLs.reduce(0) { $0 + PrivateFiles.size(of: $1) }) }
}

/// Owns the export's private staging folder until the share sheet closes.
/// A cancelled handoff may release the file before a sheet ever appears.
nonisolated final class TemporaryShareFile: Identifiable, Sendable {
    let id = UUID()
    let url: URL

    init(url: URL) { self.url = url }

    func discard() {
        let folder = url.deletingLastPathComponent()
        guard UUID(uuidString: folder.lastPathComponent) != nil,
              folder.deletingLastPathComponent().standardizedFileURL == URL.temporaryDirectory.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    deinit { discard() }
}
