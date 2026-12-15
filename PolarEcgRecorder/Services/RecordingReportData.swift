import Foundation

/// Calculate only the summary for each continuous recording. No event clip
/// contributes to heart-rate extrema, even if its ECG spans a full minute.
nonisolated struct RecordingReportData {
    let root: String
    let extent: Range<UInt64>?
    let excerpts: [HeartRateExcerpt]
    let hasGaps: Bool

    init(root: String, request: ReportRequest) throws {
        self.root = root
        let period = request.selection.period
        let parts = request.catalog.entries.filter { entry in
            guard entry.group.recordingRootKey == root, !entry.group.isEventClip else { return false }
            guard let period else { return true }
            return entry.extent?.overlaps(period) == true
        }.sorted { ($0.group.partNumber ?? 0) < ($1.group.partNumber ?? 0) }
        var coverage: [Range<UInt64>] = []
        var hr: [HRSample] = []
        var spanStart: UInt64?
        var previous: UInt64?
        var first: UInt64?
        var last: UInt64?
        var gap = false
        let limit = period?.upperBound ?? UInt64.max
        func closeSpan(before boundary: UInt64 = .max) {
            defer { spanStart = nil; previous = nil }
            guard let start = spanStart, let previous else { return }
            // Never extend a run backwards across a signal break or a flag.
            let lower = start == first ? (period?.lowerBound ?? 0) : start
            if let span = ReportECGTiming.minuteCoverage(first: start, last: previous,
                                                         lowerLimit: lower, upperLimit: min(boundary, limit)) {
                coverage.append(span)
            }
        }
        for part in parts {
            try Task.checkCancellation()
            hr += ECGAnalyzer.parseHR(part.group.hrURL).filter { period?.contains($0.timestamp) ?? true }
            let samples = ECGAnalyzer.parseECG(part.group.ecgURL)
            if samples.isEmpty { gap = true; closeSpan() }
            for sample in samples where period?.contains(sample.timestamp) ?? true {
                if first == nil { first = sample.timestamp }
                last = sample.timestamp
                if sample.isCorrupt {
                    gap = true
                    closeSpan(before: sample.timestamp)
                    continue
                }
                if let previous, !ECGPlotGeometry.contiguous(previous, sample.timestamp) {
                    gap = true
                    closeSpan(before: sample.timestamp)
                }
                if spanStart == nil { spanStart = sample.timestamp }
                previous = sample.timestamp
            }
        }
        closeSpan()
        if let first, let last, last >= first {
            let lower = min(first, coverage.first?.lowerBound ?? first)
            extent = lower..<ReportECGTiming.end(after: last, limit: limit)
        } else {
            extent = nil
        }
        hasGaps = gap
        excerpts = HeartRateExcerptSelector.select(hr: hr, coverage: coverage,
                                                   averageSeconds: request.averageSeconds)
    }
}

nonisolated struct ReportSignal {
    var ecg: [ECGSample] = []
    var hr: [HRSample] = []
    var rr: [HRVSample] = []
    var stabilized: [Double]?

    func incomplete(in range: Range<UInt64>) -> Bool {
        guard let first = ecg.first, let last = ecg.last,
              range.contains(first.timestamp), range.contains(last.timestamp),
              first.timestamp - range.lowerBound <= ReportECGTiming.edgeTolerance,
              range.upperBound - last.timestamp <= ReportECGTiming.edgeTolerance else { return true }
        return ecg.contains(where: \.isCorrupt) ||
            zip(ecg, ecg.dropFirst()).contains { !ECGPlotGeometry.contiguous($0.timestamp, $1.timestamp) }
    }
}

/// Index the actual HR and RR times once per source. A part can contain vital
/// readings outside its ECG coverage, including during a gap or hour change.
/// Keep only the two most recent matching parts for a boundary-spanning strip.
nonisolated final class ReportVitalIndex {
    struct Rows {
        let hr: [HRSample]
        let rr: [HRVSample]

        init(group: SessionGroup) {
            hr = ECGAnalyzer.parseHR(group.hrURL).sorted { $0.timestamp < $1.timestamp }
            rr = ECGAnalyzer.parseHRV(group.hrvURL).sorted { $0.timestamp < $1.timestamp }
        }

        var extent: ClosedRange<UInt64>? {
            guard let first = [hr.first?.timestamp, rr.first?.timestamp].compactMap({ $0 }).min(),
                  let last = [hr.last?.timestamp, rr.last?.timestamp].compactMap({ $0 }).max() else { return nil }
            return first...last
        }
    }

    private let load: (SessionGroup) -> Rows
    private var extents: [String: ClosedRange<UInt64>] = [:]
    private var empty: Set<String> = []
    private var recent: [(id: String, rows: Rows)] = []

    init(load: @escaping (SessionGroup) -> Rows = Rows.init(group:)) {
        self.load = load
    }

    func rows(for group: SessionGroup, in range: Range<UInt64>) -> Rows? {
        let id = group.id
        guard !empty.contains(id), extents[id]?.overlaps(range) != false else { return nil }
        if let index = recent.firstIndex(where: { $0.id == id }) {
            let hit = recent.remove(at: index)
            recent.append(hit)
            return hit.rows
        }
        let rows = load(group)
        guard let extent = rows.extent else {
            empty.insert(id)
            return nil
        }
        extents[id] = extent
        guard extent.overlaps(range) else { return nil }
        if recent.count == 2 { recent.removeFirst() }
        recent.append((id, rows))
        return rows
    }
}

/// A single hourly file plus the section being rendered. Never put a full day
/// of ECG in memory. Prefer the recording over copies in the event clip.
nonisolated final class ReportSignalReader {
    private let entries: [ReportCatalog.Entry]
    private let vitals: ReportVitalIndex
    private var cachedID: String?
    private var cachedECG: [ECGSample] = []

    init(catalog: ReportCatalog, vitals: ReportVitalIndex = ReportVitalIndex()) {
        self.vitals = vitals
        entries = catalog.entries.sorted { a, b in
            if a.group.isEventClip != b.group.isEventClip { return !a.group.isEventClip }
            return a.group.sessionKey < b.group.sessionKey
        }
    }

    func read(_ section: ReportSection, includeVitals: Bool, stabilize: Bool = false) -> ReportSignal {
        let range = section.range
        let pad = stabilize ? RecordedECGFilter.contextMilliseconds : 0
        let lower = range.lowerBound - min(pad, range.lowerBound)
        let upper = range.upperBound + min(pad, UInt64.max - range.upperBound)
        let context = lower..<upper
        var output = ReportSignal()
        var ecgTimes = Set<UInt64>(), hrTimes = Set<UInt64>(), rrTimes = Set<UInt64>()
        for entry in entries where section.roots.contains(entry.group.recordingRootKey) {
            let group = entry.group
            if entry.extent?.overlaps(context) ?? true {
                // A short matching clip must not evict an entire cached hour.
                let samples: [ECGSample]
                if group.isEventClip {
                    samples = ECGAnalyzer.parseECG(group.ecgURL).sorted { $0.timestamp < $1.timestamp }
                } else {
                    if cachedID != group.id {
                        cachedECG = ECGAnalyzer.parseECG(group.ecgURL).sorted { $0.timestamp < $1.timestamp }
                        cachedID = group.id
                    }
                    samples = cachedECG
                }
                let indices = ECGWindow.indices(in: samples, from: lower, to: upper)
                // Deduplicate across sources only. A real repeated timestamp
                // within a source must survive CSV export and fail binary fitting.
                let incoming = samples[indices].filter { !ecgTimes.contains($0.timestamp) }
                output.ecg.append(contentsOf: incoming)
                ecgTimes.formUnion(incoming.lazy.map(\.timestamp))
            }
            // HR and RR packets can land just outside the corresponding ECG file.
            // Coalesced deliveries may share a millisecond. Suppress copies from
            // overlapping files only after preserving all rows from this source.
            guard includeVitals, let rows = vitals.rows(for: group, in: range) else { continue }
            let hrIndices = ECGWindow.indices(in: rows.hr, from: range.lowerBound, to: range.upperBound, timestamp: \.timestamp)
            let rrIndices = ECGWindow.indices(in: rows.rr, from: range.lowerBound, to: range.upperBound, timestamp: \.timestamp)
            let hr = rows.hr[hrIndices].filter { !hrTimes.contains($0.timestamp) }
            let rr = rows.rr[rrIndices].filter { !rrTimes.contains($0.timestamp) }
            output.hr.append(contentsOf: hr)
            output.rr.append(contentsOf: rr)
            hrTimes.formUnion(hr.lazy.map(\.timestamp))
            rrTimes.formUnion(rr.lazy.map(\.timestamp))
        }
        output.ecg.sort { $0.timestamp < $1.timestamp }
        if stabilize {
            // Context may influence the filter only. Never include these extra
            // timestamps or values in PDF rows, event lists or export files.
            let visible = ECGWindow.indices(in: output.ecg, from: range.lowerBound, to: range.upperBound)
            output.stabilized = Array(RecordedECGFilter.values(output.ecg)[visible])
            output.ecg = Array(output.ecg[visible])
        }
        output.hr.sort { $0.timestamp < $1.timestamp }
        output.rr.sort { $0.timestamp < $1.timestamp }
        return output
    }
}

nonisolated struct HeartRateExcerpt: Equatable {
    let range: Range<UInt64>
    let average: Range<UInt64>
    let bpm: Double
    let slowest: Bool
}

nonisolated enum HeartRateExcerptSelector {
    /// Mean of observed sensor readings in a time window. Walk each contiguous
    /// run once. A missing HR update over two seconds, an invalid rate, a
    /// flagged ECG sample or an ECG gap breaks eligibility for the whole strip.
    static func select(hr: [HRSample], coverage: [Range<UInt64>], averageSeconds: Int = 30) -> [HeartRateExcerpt] {
        let minute = ReportECGTiming.minute
        let width = UInt64(min(60, max(15, averageSeconds))) * 1000
        let readings = hr.sorted { $0.timestamp < $1.timestamp }
        var low: HeartRateExcerpt?
        var high: HeartRateExcerpt?

        func consider(run: ArraySlice<HRSample>, in span: Range<UInt64>) {
            guard let first = run.first, let last = run.last else { return }
            // Allow one reporting interval of phase difference at either edge.
            let start = max(span.lowerBound, first.timestamp - min(first.timestamp, 1_000))
            let end = min(span.upperBound, min(last.timestamp, UInt64.max - 1_000) + 1_000)
            guard end >= start, end - start >= minute else { return }
            var lower = run.startIndex, upper = lower, total = 0
            let lastStart = end - width
            var t = start
            while true {
                while upper < run.endIndex, run[upper].timestamp < t + width {
                    total += Int(run[upper].bpm)
                    upper += 1
                }
                while lower < upper, run[lower].timestamp < t {
                    total -= Int(run[lower].bpm)
                    lower += 1
                }
                guard upper > lower else { break }
                let bpm = Double(total) / Double(upper - lower)
                let offset = (minute - width) / 2
                let stripStart = min(max(start, t - min(t, offset)), end - minute)
                func excerpt(slowest: Bool) -> HeartRateExcerpt {
                    HeartRateExcerpt(range: stripStart..<(stripStart + minute), average: t..<(t + width),
                                     bpm: bpm, slowest: slowest)
                }
                if bpm < (low?.bpm ?? .infinity) { low = excerpt(slowest: true) }
                if bpm > (high?.bpm ?? -.infinity) { high = excerpt(slowest: false) }

                // In [t, t + width), a reading at x enters at x - width + 1
                // and leaves at x + 1. Visit both transitions in order. Each
                // cursor advances once per reading, including equal timestamps.
                guard t < lastStart else { break }
                let leave = run[lower].timestamp + 1
                let enter = upper < run.endIndex ? run[upper].timestamp - width + 1 : lastStart
                t = min(leave, enter, lastStart)
            }
        }

        var cursor = 0
        for span in coverage.sorted(by: { $0.lowerBound < $1.lowerBound })
        where span.upperBound - span.lowerBound >= minute {
            while cursor < readings.count, readings[cursor].timestamp < span.lowerBound { cursor += 1 }
            var runStart = cursor
            var validFrom = span.lowerBound
            while cursor < readings.count, readings[cursor].timestamp < span.upperBound {
                let item = readings[cursor]
                if !item.isUsable {
                    // The one-second edge allowance cannot extend a strip
                    // across an explicit loss of contact or invalid rate.
                    consider(run: readings[runStart..<cursor], in: validFrom..<item.timestamp)
                    validFrom = item.timestamp + 1
                    repeat { cursor += 1 } while cursor < readings.count && readings[cursor].timestamp == item.timestamp
                    runStart = cursor
                    continue
                }
                if cursor > runStart && item.timestamp - readings[cursor - 1].timestamp > 2_000 {
                    consider(run: readings[runStart..<cursor], in: validFrom..<item.timestamp)
                    runStart = cursor
                }
                cursor += 1
            }
            consider(run: readings[runStart..<cursor], in: validFrom..<span.upperBound)
        }
        return [low, high].compactMap { $0 }
    }
}
