import Foundation

/// Derived sidecars are opt-in. No raw voltages, profile or free text in metadata.
nonisolated enum AnalysisExport {
    private struct Metadata: Encodable {
        let version = "1.0"
        let algorithm = "ecg-review-1"
        let experimental = true
        let nominalHz = 130
        let timeUnit = "unix_ms"
        let voltageUnit = "uV"
        let endExclusive = true
        let sensor = "Polar H10"
        let ecgTime = "sensor clock anchored to phone"
        let rrTime = "packet receipt. Estimated end subtracts later RR durations in the packet. No transport delay correction."
        let match = "Unique sequence within 4000 ms of estimate. Blank means unassigned. Difference = ECG interval minus RR."
        let peakQuality = "Heuristic signal quality around the deflection, not a probability."
        let start: UInt64
        let end: UInt64
        let samples: Int
        let timeZone: String
    }

    private struct Context: Encodable {
        let pressUnixMs: UInt64
        let estimatedSymptomUnixMs: UInt64?
        let note: SymptomNote
    }

    static func write(review: ECGReview, signal: ReportSignal, section: ReportSection, request: ReportRequest,
                      save: (String, String) throws -> Void) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if request.includeContext {
            let contexts = section.marks.compactMap { mark -> Context? in
                guard request.selection.marks.contains(mark), let note = request.notes[mark] else { return nil }
                return Context(pressUnixMs: mark, estimatedSymptomUnixMs: note.estimatedTime(for: mark), note: note)
            }
            if !contexts.isEmpty { try save(String(decoding: encoder.encode(contexts), as: UTF8.self), "_Event-Context.json") }
        }
        guard request.analysis else { return }
        let metadata = Metadata(start: section.range.lowerBound, end: section.range.upperBound,
                                samples: signal.ecg.count, timeZone: TimeZone.current.identifier)
        try save(String(decoding: encoder.encode(metadata), as: UTF8.self), "_Metadata.json")
        var quality = "start_unix_ms,end_exclusive_unix_ms,quality,reason\n"
        for item in review.timeline.segments {
            quality += "\(item.range.lowerBound),\(item.range.upperBound),\(item.quality.rawValue),\(item.issue?.rawValue ?? "")\n"
        }
        try save(quality, "_Signal-Quality.csv")
        var peaks = "timestamp_unix_ms,microvolts,signal_quality,interval_ms\n"
        for peak in review.peaks {
            peaks += "\(peak.time),\(peak.microVolts),\(peak.quality.rawValue),\(peak.separation.map(String.init) ?? "")\n"
        }
        try save(peaks, "_ECG-Peaks.csv")
        var intervals = "start_unix_ms,end_unix_ms,type,duration_ms,local_median_ms,matched_rr_ms\n"
        for item in review.intervals {
            intervals += "\(item.start),\(item.end),\(item.kind.rawValue),\(item.duration),\(item.typical),\(item.sensor.map(String.init) ?? "")\n"
        }
        try save(intervals, "_Interval-Candidates.csv")
        var rr = "packet_unix_ms,index_in_packet,rr_ms,contact,estimated_end_unix_ms,matched_ecg_unix_ms,difference_ms,alignment\n"
        for row in review.timing {
            let end = row.estimatedEnd.map(String.init) ?? ""
            let time = row.ecgTime.map(String.init) ?? ""
            let difference = row.errorMS.map(String.init) ?? ""
            let status = row.ecgTime == nil ? "unassigned" : "sequence_estimate"
            rr += "\(row.packetTime),\(row.position),\(row.duration),\(row.contact.rawValue),\(end),\(time),\(difference),\(status)\n"
        }
        try save(rr, "_RR-Alignment.csv")
    }
}
