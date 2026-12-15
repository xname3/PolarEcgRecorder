import Foundation

// MARK: - DataIntegrityError
nonisolated public enum DataIntegrityError: LocalizedError {
    case insufficientECGData(expected: Int, actual: Int)
    case noData
    
    public var errorDescription: String? {
        switch self {
        case .insufficientECGData(let expected, let actual):
            return AppLocalization.current.text("Incomplete ECG coverage. Expected ~\(expected) samples, but found only \(actual).")
        case .noData:
            return AppLocalization.current.text("No usable ECG samples are available in this file. You can still share any source files from recording history.")
        }
    }
}

// MARK: - ECG Analyzer
nonisolated public enum ECGAnalyzer {
    
    // MARK: - Data Validation & Parsing
    
    @discardableResult
    public static func validateDataIntegrity(ecg: inout [ECGSample], hr: inout [HRSample], hrv: inout [HRVSample]) throws -> [String] {
        var warnings: [String] = []
        ecg.sort { $0.timestamp < $1.timestamp }
        hr.sort { $0.timestamp < $1.timestamp }
        hrv.sort { $0.timestamp < $1.timestamp }
        
        guard let firstEcg = ecg.first, let lastEcg = ecg.last else { throw DataIntegrityError.noData }
        let durationInSeconds = Double(lastEcg.timestamp - firstEcg.timestamp) / 1000.0
        guard durationInSeconds > 0 else { throw DataIntegrityError.noData }
        
        let validEcgCount = ecg.lazy.filter { !$0.isCorrupt }.count
        let expectedECG = Int(durationInSeconds * 130.0)
        if Double(validEcgCount) < Double(expectedECG) * 0.80 {
            warnings.append(DataIntegrityError.insufficientECGData(expected: expectedECG, actual: validEcgCount).localizedDescription)
        }
        var count = 0
        var longest: UInt64 = 0
        for (a, b) in zip(ecg, ecg.dropFirst()) where !ECGPlotGeometry.contiguous(a.timestamp, b.timestamp) {
            count += 1
            longest = max(longest, b.timestamp - a.timestamp)
        }
        if count > 0 {
            warnings.append(AppLocalization.current.text("ECG has \(count) timing gaps; the longest is \(longest) ms. Missing intervals are not reconstructed."))
        }

        if hr.isEmpty { warnings.append(AppLocalization.current.text("No heart-rate data was recorded. The ECG is still available.")) }
        if hr.contains(where: { $0.contact == .lost }) {
            warnings.append(AppLocalization.current.text("The strap reported contact loss. Affected HR and RR values are marked in CSV and excluded from calculations."))
        }

        if hrv.isEmpty { warnings.append(AppLocalization.current.text("No RR interval data was recorded; HRV is unavailable.")) }
        if ecg.contains(where: \.isCorrupt) { warnings.append(AppLocalization.current.text("Flagged samples are preserved in CSV and omitted from the displayed curve.")) }

        return warnings
    }

    public static func parseECG(_ url: URL?) -> [ECGSample] {
        guard let url, let raw = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        // A full hour is 468,000 rows. Walk substrings without allocating an
        // array of rows or bridging each numeric field through NSString.
        var samples: [ECGSample] = []
        samples.reserveCapacity(min(468_000, raw.utf8.count / 19))
        guard let header = raw.firstIndex(of: "\n") else { return [] }
        var rest = raw[raw.index(after: header)...]
        while let newline = rest.firstIndex(of: "\n") {
            let line = rest[..<newline]
            rest = rest[rest.index(after: newline)...]
            if let sample = ecgSample(line) { samples.append(sample) }
        }
        return samples
    }

    static func ecgSample(_ line: Substring) -> ECGSample? {
        guard let first = line.firstIndex(of: ","), let ts = UInt64(line[..<first]) else { return nil }
        let values = line[line.index(after: first)...]
        guard let comma = values.firstIndex(of: ","), let voltage = Int32(values[..<comma]) else { return nil }
        let tags = values[values.index(after: comma)...]
        return ECGSample(timestamp: ts, microVolts: voltage,
                         isEvent: tags.hasPrefix("EVENT"), isCorrupt: tags.hasSuffix("CORRUPT"))
    }

    private static func vitalRows<T>(_ url: URL?, kind: RecordingCSV,
                                     decode: (UInt64, [Substring], SensorContact) -> T?) -> [T] {
        guard let url, let raw = try? String(contentsOf: url, encoding: .utf8),
              raw.hasPrefix(kind.header) else { return [] }
        // The last component is either empty or an interrupted write.
        return raw.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().dropLast().compactMap { line in
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count == 4, let ts = UInt64(fields[0]),
                  let contact = SensorContact(rawValue: String(fields[3])) else { return nil }
            return decode(ts, fields, contact)
        }
    }

    public static func parseHR(_ url: URL?) -> [HRSample] {
        vitalRows(url, kind: .hr) { ts, fields, contact in
            guard let bpm = UInt8(fields[1]) else { return nil }
            return HRSample(timestamp: ts, bpm: bpm, contact: contact)
        }
    }

    public static func parseHRV(_ url: URL?) -> [HRVSample] {
        vitalRows(url, kind: .rr) { ts, p, contact in
            let rmssd = Double(p[1]).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            let rrs = p[2].split(separator: ";").compactMap { Int($0) }
            return HRVSample(timestamp: ts, rmssd: rmssd, rrIntervals: rrs, contact: contact)
        }
    }
    
    // MARK: - High-Pass Filter (Baseline Wander Removal)
    
    /// 2nd-order Butterworth IIR high-pass filter. Removes baseline drift below cutoff.
    public static func applyHighPassFilter(
        to samples: [ECGSample],
        sampleRate: Double = 130.0,
        cutoff: Double = 0.67
    ) -> [Double] {
        var filter = ECGDisplayFilter(sampleRate: sampleRate, cutoff: cutoff)
        return samples.map { filter.process($0) ?? 0 }
    }
    
    public static func analyze(ecgData: [ECGSample], hrData: [HRSample] = [], warnings: [String] = []) -> SessionSummary {
        let bpms = hrData.filter(\.isUsable).map { Double($0.bpm) }
        let flagged = ecgData.lazy.filter(\.isCorrupt).count
        return SessionSummary(
            artifactPercent: ecgData.isEmpty ? 0 : Double(flagged) * 100 / Double(ecgData.count),
            minHRBpm: bpms.min() ?? 0, maxHRBpm: bpms.max() ?? 0,
            avgHRBpm: bpms.isEmpty ? 0 : bpms.reduce(0, +) / Double(bpms.count),
            warnings: warnings
        )
    }

    /// Only the event ledger records exact press times. A sample flag can
    /// occur later, and a final press need not have a subsequent sample.
    static func eventTimestamps(group: SessionGroup) -> [UInt64] {
        guard let url = group.eventURL else { return [] }
        return (try? readEventLedger(at: url)) ?? []
    }

    static func readEventLedger(at url: URL) throws -> [UInt64] {
        let raw = try String(contentsOf: url, encoding: .utf8)
        guard raw.hasPrefix(RecordingCSV.events.header) else { throw DataIntegrityError.noData }
        return raw.split(separator: "\n", omittingEmptySubsequences: false)
            .dropFirst().dropLast().compactMap { UInt64($0) }.sorted()
    }
}
