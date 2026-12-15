import Foundation

nonisolated enum ExportName {
    static func utc(_ timestamp: UInt64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss.SSS'Z'"
        return formatter.string(from: Date(timeIntervalSince1970: Double(timestamp) / 1000))
    }

    static func section(_ section: ReportSection, index: Int) -> String {
        let kind: String
        if section.measurement != nil && section.marks.isEmpty && section.excerpts.isEmpty { kind = "Measurement" }
        else if section.excerpts.isEmpty { kind = "Event" }
        else if section.excerpts.count > 1 { kind = "HR-Min-Max" }
        else { kind = section.excerpts[0].slowest ? "HR-Min" : "HR-Max" }
        return String(format: "ECG-%03d", index + 1) + "_\(kind)_" + utc(section.range.lowerBound)
    }
}

/// A full source export bypasses reporting, timestamps, filtering and parsing.
/// Only the copy's name changes. Never put the recording directory in the share sheet.
nonisolated struct SourceFile: Identifiable, Sendable {
    enum Kind: String, Sendable {
        case ecg = "ECG_RAW", hr = "HR_BPM", rr = "HRV_RR", events = "EVENT_Marks"

        func title(_ l: AppLocalization) -> String {
            switch self {
            case .ecg: l.text("Original ECG · µV")
            case .hr: l.text("Heart rate · bpm")
            case .rr: l.text("HRV and RR intervals · ms")
            case .events: l.text("Button presses")
            }
        }
    }

    let url: URL
    let kind: Kind
    let name: String
    var id: URL { url }

    static func files(_ part: SessionGroup) -> [Self] {
        let sources: [(Kind, URL?)] = [(.ecg, part.ecgURL), (.hr, part.hrURL),
                                       (.rr, part.hrvURL), (.events, part.eventURL)]
        let type = part.isEventClip ? "Event" : "Continuous"
        let key = part.sessionKey
        let date = String(key.prefix(19)) + "Z"
        let suffix = String(key.dropFirst(19)).replacingOccurrences(of: "_event", with: "")
        return sources.compactMap { kind, source in
            guard let source else { return nil }
            return Self(url: source, kind: kind, name: "\(kind.rawValue)_\(type)_\(date)\(suffix).csv")
        }
    }

    @concurrent static func export(_ files: [Self]) async throws -> URL {
        guard !files.isEmpty else { throw DataIntegrityError.noData }
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: folder) } }
        try PrivateFiles.prepareDirectory(folder)
        let copies = try files.map { file in
            try Task.checkCancellation()
            let copy = folder.appendingPathComponent(file.name)
            try FileManager.default.copyItem(at: file.url, to: copy)
            try PrivateFiles.protect(copy)
            return copy
        }
        let result: URL
        if copies.count == 1 {
            result = copies[0]
        } else {
            result = folder.appendingPathComponent("Originals_\(ExportName.utc(Date().epochMilliseconds)).zip")
            try ReportArchive.write(files: copies, to: result)
            try PrivateFiles.protect(result)
            for copy in copies { try FileManager.default.removeItem(at: copy) }
        }
        try Task.checkCancellation()
        finished = true
        return result
    }
}
