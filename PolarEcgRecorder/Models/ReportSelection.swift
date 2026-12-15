import Foundation

/// One 130 Hz sample period rounded up to whole milliseconds. Only the
/// outside edges of a strip have this allowance, never an internal break.
nonisolated enum ReportECGTiming {
    static let edgeTolerance: UInt64 = 8
    static let minute: UInt64 = 60_000

    static func end(after timestamp: UInt64, limit: UInt64 = .max) -> UInt64 {
        min(limit, min(timestamp, UInt64.max - edgeTolerance) + edgeTolerance)
    }

    /// Only a nearly complete minute needs the leading sample allowance.
    /// Keep the start of longer runs unchanged for HR averaging and tie breaks.
    static func minuteCoverage(first: UInt64, last: UInt64, lowerLimit: UInt64, upperLimit: UInt64) -> Range<UInt64>? {
        let upper = end(after: last, limit: upperLimit)
        guard upper >= minute else { return nil }
        let lower = upper - minute < first
            ? max(lowerLimit, first - min(first, edgeTolerance))
            : first
        guard lower <= upper - minute else { return nil }
        return lower..<upper
    }
}

/// Milliseconds since 1970, half-open like the sample ranges in ECGWindow.
nonisolated enum ReportScope: Sendable, Hashable {
    case today, lastDay, week, month, custom, events, recording

    func interval(now: Date, calendar: Calendar = .current, from: Date, through: Date) -> Range<UInt64>? {
        let start: Date
        var end = now
        switch self {
        case .today: start = calendar.startOfDay(for: now)
        case .lastDay: start = now.addingTimeInterval(-86_400)
        case .week, .month:
            let days = self == .week ? 7 : 30
            start = calendar.date(byAdding: .day, value: -days, to: now) ?? now
        case .custom:
            start = calendar.startOfDay(for: from)
            end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: through)) ?? through
        case .events, .recording: return nil
        }
        let lower = UInt64(max(0, start.timeIntervalSince1970 * 1000))
        let upper = UInt64(max(0, end.timeIntervalSince1970 * 1000))
        return lower..<max(lower, upper)
    }
}

/// Read the small press ledgers and file boundaries up front. A month of hourly
/// recordings must not require loading a month of ECG to present the picker.
nonisolated struct ReportCatalog: Sendable {
    struct Entry: Sendable {
        let group: SessionGroup
        let marks: [UInt64]
        let extent: Range<UInt64>?
    }
    let entries: [Entry]
    let marks: [UInt64]

    init(groups: [SessionGroup]) {
        entries = groups.map { group in
            Entry(group: group, marks: ECGAnalyzer.eventTimestamps(group: group),
                  extent: Self.extent(group.ecgURL))
        }
        marks = Set(entries.flatMap(\.marks)).sorted()
    }

    private static func extent(_ url: URL?) -> Range<UInt64>? {
        guard let url, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        func times(_ bytes: Data) -> [UInt64] {
            // Drop the header (or partial first row of a tail read) and the
            // possibly unfinished row after the last newline, as in parseECG.
            let lines = String(decoding: bytes, as: UTF8.self)
                .split(separator: "\n", omittingEmptySubsequences: false)
            return lines.dropFirst().dropLast().compactMap { ECGAnalyzer.ecgSample($0)?.timestamp }
        }
        do {
            guard let head = try handle.read(upToCount: 1024) else { return nil }
            let firstRows = times(head)
            let count = try handle.seekToEnd()
            let last: UInt64?
            if count > 1024 {
                try handle.seek(toOffset: count - 1024)
                guard let tail = try handle.read(upToCount: 1024) else { return nil }
                last = times(tail).last
            } else {
                last = firstRows.last
            }
            guard let first = firstRows.first, let last, last >= first, last < UInt64.max else { return nil }
            return first..<ReportECGTiming.end(after: last)
        } catch { return nil }
    }

    func selection(period: Range<UInt64>?, includingRecordings: Bool) -> ReportSelection {
        let selected = marks.filter { period?.contains($0) ?? true }
        let recordings = entries.filter { entry in
            guard includingRecordings, !entry.group.isEventClip, let extent = entry.extent else { return false }
            return period?.overlaps(extent) ?? true
        }
        return ReportSelection(marks: selected, roots: Set(recordings.map(\.group.recordingRootKey)), period: period)
    }

    func selection(group: SessionGroup) -> ReportSelection {
        let matching = entries.filter { $0.group.recordingRootKey == group.recordingRootKey }
        return ReportSelection(marks: Set(matching.flatMap(\.marks)).sorted(),
                               roots: group.isEventClip ? [] : [group.recordingRootKey])
    }
}

nonisolated struct ReportSelection: Sendable {
    let marks: [UInt64]
    var roots: Set<String> = []
    var period: Range<UInt64>?
    var isEmpty: Bool { marks.isEmpty && roots.isEmpty }
}

nonisolated enum ReportTrace: String, Sendable, CaseIterable {
    case original, stabilized, both

    func title(_ l: AppLocalization) -> String {
        switch self {
        case .original: l.text("Original ECG")
        case .stabilized: l.text("Stabilized ECG")
        case .both: l.text("Both traces on separate pages")
        }
    }
}

nonisolated struct ReportRequest: Sendable {
    let catalog: ReportCatalog
    let selection: ReportSelection
    var averageSeconds = 30
    var profile: [String: String] = [:]
    var notes: [UInt64: SymptomNote] = [:]
    var csv = false
    var edf = false
    var ishne = false
    var localization = AppLocalization.current
    var trace: ReportTrace = .original
    var analysis = false
    var includeContext = false
    var rrGraph = false
    var detail = false
    var measurement: ECGMeasurement?
    var measurementRoot: String?
    var requiresArchive: Bool { csv || edf || ishne || analysis || includeContext }
}

/// A section is a single printed time span. The allowed roots constrain every
/// read, including the optional exports, even when unrelated clips overlap it.
nonisolated struct ReportSection {
    var range: Range<UInt64>
    var marks: [UInt64]
    var roots: Set<String>
    var excerpts: [HeartRateExcerpt] = []
    var measurement: ECGMeasurement?

    static func events(selection: ReportSelection, catalog: ReportCatalog) -> [Self] {
        var rootsByMark: [UInt64: Set<String>] = [:]
        for entry in catalog.entries {
            for mark in entry.marks {
                rootsByMark[mark, default: []].insert(entry.group.recordingRootKey)
            }
        }
        var result: [Self] = []
        for mark in Set(selection.marks).sorted() {
            guard let roots = rootsByMark[mark], mark <= UInt64.max - 15_000 else { continue }
            let window = EventCaptureWindow(markedAt: mark)
            if let last = result.last, last.range.upperBound > window.start {
                let index = result.count - 1
                result[index].range = last.range.lowerBound..<window.end
                result[index].marks.append(mark)
                result[index].roots.formUnion(roots)
            } else {
                result.append(Self(range: window.start..<window.end, marks: [mark], roots: roots))
            }
        }
        return result
    }
}
