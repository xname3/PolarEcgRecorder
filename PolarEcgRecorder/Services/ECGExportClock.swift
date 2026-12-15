import Foundation

/// A measured H10 clock need not run at exactly 130 Hz. Fit the cadence using
/// adjacent ticks only. A radio gap must never be treated as a slower sensor.
nonisolated struct ECGExportClock {
    static let nominal = 130
    let recordDuration: Double
    var frequency: Double { Double(Self.nominal) / recordDuration }

    init(samples: [ECGSample]) throws {
        var milliseconds = 0.0
        var intervals = 0
        for (a, b) in zip(samples, samples.dropFirst()) {
            guard b.timestamp > a.timestamp else {
                throw EDFExporter.ExportError.invalid(AppLocalization.current.text("Samples are not in timestamp order."))
            }
            let delta = b.timestamp - a.timestamp
            if (7...8).contains(delta) {
                milliseconds += Double(delta)
                intervals += 1
            }
        }
        let expected = Double(intervals) * 1000 / Double(Self.nominal)
        // Keep the nominal clock when the difference is explainable by rounding.
        // Six decimals fit the eight ASCII characters of an EDF duration field.
        if intervals >= Self.nominal, abs(milliseconds - expected) > 1.01,
           abs(milliseconds - expected) <= expected * 0.01 {
            recordDuration = (milliseconds / expected * 1_000_000).rounded() / 1_000_000
        } else {
            recordDuration = 1
        }
    }

    var durationField: String {
        recordDuration == 1 ? "1" :
            String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), recordDuration)
    }

    func position(_ milliseconds: UInt64) -> Int {
        Int((Double(milliseconds) * frequency / 1000).rounded())
    }

    func seconds(_ slots: Int) -> Double { Double(slots) / frequency }
}
