import Foundation

/// EDF+C with a clock-fitted ECG channel, a sample-status channel and EDF+ annotations.
/// Missing/flagged slots are explicitly masked; no interpolation is performed.
nonisolated enum EDFExporter {
    enum ExportError: LocalizedError {
        case invalid(String)
        var errorDescription: String? {
            switch self { case .invalid(let reason): return AppLocalization.current.text("EDF+ export: ") + reason }
        }
    }
    private struct Annotation {
        let onset: Double
        let duration: Double?
        let text: String
    }
    static func write(samples: [ECGSample], events: [UInt64], to url: URL, timeZone: TimeZone = .current,
                      requestedRange: Range<UInt64>? = nil) throws {
        guard let first = samples.first, let last = samples.last, samples.count > 1,
              last.timestamp > first.timestamp else { throw DataIntegrityError.noData }
        let start = requestedRange?.lowerBound ?? first.timestamp
        let end = requestedRange?.upperBound ?? last.timestamp
        guard start <= first.timestamp, last.timestamp <= end else { throw DataIntegrityError.noData }
        let duration = Double(end - start) / 1000
        guard duration < 86_400 else {
            throw ExportError.invalid(AppLocalization.current.text("This file spans 24 hours or more. Export individual hourly parts or use CSV."))
        }
        // Preserve the phase of the first observed sample. Lead-in slots
        // represent unavailable history when a mark occurs just after startup.
        let clock = try ECGExportClock(samples: samples)
        let leadingSlots = Int(Double(first.timestamp - start) * clock.frequency / 1000)
        let lead = clock.seconds(leadingSlots)
        let firstFraction = Double(first.timestamp % 1000) / 1000
        let wholeSeconds = floor(firstFraction - lead)
        let fraction = firstFraction - lead - wholeSeconds
        let date = Date(timeIntervalSince1970: Double(first.timestamp / 1000) + wholeSeconds)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        guard (1985...2084).contains(calendar.component(.year, from: date)) else {
            throw ExportError.invalid(AppLocalization.current.text("The recording date must be between 1985 and 2084."))
        }
        func position(_ timestamp: UInt64) -> Int {
            leadingSlots + clock.position(timestamp - first.timestamp)
        }
        let lastPosition = position(last.timestamp)
        let requestedSlots = max(lastPosition + 1, position(end))
        let recordCount = (requestedSlots + 129) / 130
        var annotations: [Int: [Annotation]] = [:]
        func add(_ seconds: Double, duration: Double? = nil, _ text: String) {
            let record = min(recordCount - 1, max(0, Int(floor(seconds / clock.recordDuration))))
            annotations[record, default: []].append(Annotation(onset: fraction + seconds, duration: duration, text: text))
        }
        func flagged(_ sample: ECGSample) -> Bool { sample.isCorrupt || abs(Int64(sample.microVolts)) > 500_000 }
        var previous = -1
        var minimum: Int32 = 0, maximum: Int32 = 0
        var validCount = 0
        var flagStart: Int?
        func closeFlags(at end: Int) {
            if let start = flagStart {
                add(clock.seconds(start), duration: clock.seconds(end - start), "BAD ECG: flagged samples; ECG placeholders; Sample status=2")
                flagStart = nil
            }
        }
        for (offset, sample) in samples.enumerated() {
            guard sample.timestamp >= first.timestamp, sample.timestamp <= last.timestamp else { throw ExportError.invalid(AppLocalization.current.text("Samples are not in timestamp order.")) }
            let index = position(sample.timestamp)
            let continuous = offset > 0 && ECGPlotGeometry.contiguous(samples[offset - 1].timestamp, sample.timestamp)
            guard index > previous, offset == 0 || (continuous ? index == previous + 1 : index > previous + 1) else {
                throw ExportError.invalid(AppLocalization.current.text("Timing cannot be represented on a uniform grid. Use the original CSV."))
            }
            if index > previous + 1 {
                closeFlags(at: previous + 1)
                add(clock.seconds(previous + 1), duration: clock.seconds(index - previous - 1),
                    "BAD ECG: missing samples; ECG placeholders; Sample status=0")
            }
            if flagged(sample) {
                if flagStart == nil { flagStart = index }
            } else {
                closeFlags(at: index)
                minimum = min(minimum, sample.microVolts); maximum = max(maximum, sample.microVolts)
                validCount += 1
            }
            previous = index
        }
        closeFlags(at: lastPosition + 1)
        guard validCount > 0 else { throw ExportError.invalid(AppLocalization.current.text("No unflagged ECG samples are available.")) }
        if lastPosition + 1 < requestedSlots {
            add(clock.seconds(lastPosition + 1), duration: clock.seconds(requestedSlots - lastPosition - 1),
                "BAD ECG: missing samples; ECG placeholders; Sample status=0")
        }
        if requestedSlots < recordCount * 130 {
            add(clock.seconds(requestedSlots), duration: clock.seconds(recordCount * 130 - requestedSlots),
                "BAD ECG: end padding; no recorded samples; Sample status=0")
        }
        // Full signed 16-bit range, with explicit physical calibration. Avoid a
        // needless amplitude rescaling for signals already within Int16 range.
        if minimum >= -32768 && maximum <= 32767 { minimum = -32768; maximum = 32767 }
        let step = Double(Int64(maximum) - Int64(minimum)) / 65535
        add(0, "Polar H10 single-channel ECG; no software filtering; not a diagnostic interpretation")
        add(0, "Sample status: 1=recorded, 0=missing/padding, 2=flagged. Exclude status 0 and 2 from viewing and analysis; ECG zeros there are placeholders, not asystole.")
        add(0, "130 samples per \(clock.durationField) s; nearest grid, no interpolation. See CSV for exact timestamps.")
        add(0, String(format: "ECG quantization step %.6f uV; maximum rounding error %.6f uV", locale: Locale(identifier: "en_US_POSIX"), step, step / 2))
        add(0, "Header local timezone: \(timeZone.identifier); UTC offset at start: \(timeZone.secondsFromGMT(for: date)) seconds")
        add(lead + Double(last.timestamp - first.timestamp) / 1000, "Last recorded ECG sample")
        for event in events.sorted() {
            let seconds = lead + (Double(event) - Double(first.timestamp)) / 1000
            add(seconds, "User button press")
        }
        func decimal(_ value: Double, signed: Bool = false) -> String {
            String(format: signed ? "%+.7f" : "%.7f", locale: Locale(identifier: "en_US_POSIX"), value)
        }
        func annotationBytes(_ record: Int) -> Data {
            var value = decimal(fraction + Double(record) * clock.recordDuration, signed: true) + "\u{14}\u{14}\0"
            for annotation in (annotations[record] ?? []).sorted(by: { $0.onset < $1.onset }) {
                value += decimal(annotation.onset, signed: true)
                if let duration = annotation.duration { value += "\u{15}" + decimal(duration) }
                value += "\u{14}" + annotation.text + "\u{14}\0"
            }
            return Data(value.utf8)
        }
        var annotationSize = 32
        for record in annotations.keys { annotationSize = max(annotationSize, annotationBytes(record).count) }
        annotationSize += annotationSize % 2
        guard 520 + annotationSize <= 61_440 else {
            throw ExportError.invalid(AppLocalization.current.text("Too many annotations in a single second to fit an EDF+ data record."))
        }
        func field(_ value: String, _ size: Int) throws -> Data {
            let bytes = Array(value.utf8)
            guard bytes.count <= size, bytes.allSatisfy({ (32...126).contains($0) }) else {
                throw ExportError.invalid(AppLocalization.current.text("A header field cannot be represented safely."))
            }
            return Data(bytes + Array(repeating: 32, count: size - bytes.count))
        }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar; formatter.timeZone = timeZone
        func dateString(_ format: String) -> String { formatter.dateFormat = format; return formatter.string(from: date) }
        var header = Data()
        for (value, length) in [
            ("0", 8), ("X X X X", 80), ("Startdate \(dateString("dd-MMM-yyyy").uppercased()) X X Polar_H10", 80),
            (dateString("dd.MM.yy"), 8), (dateString("HH.mm.ss"), 8), ("1024", 8), ("EDF+C", 44),
            (String(recordCount), 8), (clock.durationField, 8), ("3", 4)
        ] { header.append(try field(value, length)) }
        let signalFields: [([String], Int)] = [
            (["ECG", "Sample status", "EDF Annotations"], 16),
            (["Polar H10 chest electrodes", "0=missing 1=recorded 2=flagged", ""], 80),
            (["uV", "", ""], 8),
            ([String(minimum), "0", "-1"], 8), ([String(maximum), "2", "1"], 8),
            (["-32768", "0", "-32768"], 8), (["32767", "2", "32767"], 8),
            (["No software filters; nearest fitted time grid", "", ""], 80),
            (["130", "130", String(annotationSize / 2)], 8), (["", "", ""], 32)
        ]
        for (values, length) in signalFields { for value in values { header.append(try field(value, length)) } }
        try header.write(to: url, options: .withoutOverwriting)
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: url) } }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        var sampleIndex = 0
        func digital(_ voltage: Int32) -> Int16 {
            let scaled = ((Double(voltage) - Double(minimum)) / step - 32768).rounded()
            return Int16(max(-32768, min(32767, scaled)))
        }
        for record in 0..<recordCount {
            var ecg = [Int16](repeating: digital(0), count: 130)
            var status = [Int16](repeating: 0, count: 130)
            while sampleIndex < samples.count {
                let sample = samples[sampleIndex]
                let index = position(sample.timestamp)
                guard index < (record + 1) * 130 else { break }
                let slot = index - record * 130
                status[slot] = flagged(sample) ? 2 : 1
                if !flagged(sample) { ecg[slot] = digital(sample.microVolts) }
                sampleIndex += 1
            }
            var data = Data(capacity: 520 + annotationSize)
            for value in ecg + status {
                let bits = UInt16(bitPattern: value)
                data.append(UInt8(bits & 0xff)); data.append(UInt8(bits >> 8))
            }
            let tal = annotationBytes(record)
            data.append(tal); data.append(Data(repeating: 0, count: annotationSize - tal.count))
            try handle.write(contentsOf: data)
        }
        try handle.synchronize()
        try handle.close()
        complete = true
    }
}
