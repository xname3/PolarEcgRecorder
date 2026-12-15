import Foundation

/// Badilini et al., ISHNE Holter Standard Output File Format (1998), tables 1–3.
/// A generic bipolar channel with a lossless 1 µV step. The header has only
/// whole-second precision, so ReportExporter always pairs it with exact times.
nonisolated enum ISHNEExporter {
    enum Failure: LocalizedError {
        case discontinuous, outOfRange

        var errorDescription: String? {
            switch self {
            case .discontinuous:
                return AppLocalization.current.text("ISHNE requires uninterrupted 130 Hz ECG without flagged samples. Deselect ISHNE or choose another section.")
            case .outOfRange:
                return AppLocalization.current.text("This ECG cannot be represented losslessly in ISHNE. Choose the original CSV data.")
            }
        }
    }

    static func write(samples: [ECGSample], to url: URL, timeZone: TimeZone = .current) throws {
        guard let first = samples.first, samples.count > 1, let count = Int32(exactly: samples.count) else {
            throw Failure.discontinuous
        }
        guard let clock = try? ECGExportClock(samples: samples) else { throw Failure.discontinuous }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let date = Date(timeIntervalSince1970: Double(first.timestamp / 1000))
        var header = Data()
        func short(_ value: Int) { header.appendLittleEndian(Int16(value)) }
        func dateFields(_ value: Date) {
            for field: Calendar.Component in [.day, .month, .year] { short(calendar.component(field, from: value)) }
        }
        func leadField(_ value: Int) {
            short(value)
            for _ in 1..<12 { short(-9) }
        }
        // Only integer frequencies are possible. Use the standard variable
        // comment block to disclose a fitted clock without repurposing any
        // copyright, identification or reserved fields in the fixed header.
        let comment = clock.recordDuration == 1 ? Data() :
            Data("Nominal 130 Hz. 130 samples per \(clock.durationField) s. Exact times in CSV.".utf8)
        header.appendLittleEndian(Int32(comment.count))
        header.appendLittleEndian(count)
        header.appendLittleEndian(Int32(522))
        header.appendLittleEndian(Int32(522 + comment.count))
        short(1)
        header.append(Data(repeating: 0, count: 110)) // No identifiers, sex, race or date of birth
        dateFields(date)
        dateFields(Date())
        for field: Calendar.Component in [.hour, .minute, .second] { short(calendar.component(field, from: date)) }
        short(1)
        leadField(1)    // Generic bipolar
        leadField(0)    // Unrated
        leadField(1000) // Nanovolts per integer step
        short(-9)       // Pacemaker status unavailable
        let recorder = Data("digital".utf8)
        header.append(recorder)
        header.append(Data(repeating: 0, count: 40 - recorder.count))
        short(130)
        header.append(Data(repeating: 0, count: 80 + 80 + 88))
        guard header.count == 512 else { throw Failure.outOfRange }
        header.append(comment)

        var file = Data("ISHNE1.0".utf8)
        file.appendLittleEndian(checksum(header))
        file.append(header)
        for (index, sample) in samples.enumerated() {
            guard !sample.isCorrupt, sample.timestamp >= first.timestamp,
                  index == 0 || (7...8).contains(sample.timestamp - samples[index - 1].timestamp),
                  clock.position(sample.timestamp - first.timestamp) == index else {
                throw Failure.discontinuous
            }
            guard let voltage = Int16(exactly: sample.microVolts) else { throw Failure.outOfRange }
            file.appendLittleEndian(voltage)
        }
        try file.write(to: url, options: .withoutOverwriting)
    }

    private static func checksum(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0xffff
        for byte in data {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = crc & 0x8000 == 0 ? crc << 1 : (crc << 1) ^ 0x1021 }
        }
        return crc
    }
}
