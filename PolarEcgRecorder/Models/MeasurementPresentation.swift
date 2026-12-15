import Foundation

nonisolated enum RRVariability {
    // At 300 ms per beat a 30-second window needs at most 100 intervals.
    static let capacity = 100
    private static let minimumDuration = 30_000

    /// A descriptive RMSSD for recent, uninterrupted RR data. These are conservative
    /// display heuristics, not a validated rhythm or artifact classifier. If a
    /// window fails the check, withhold the estimate and leave the RR data intact.
    /// See https://aura-healthcare.github.io/hrv-analysis/hrvanalysis.html for
    /// comparable range and successive-interval checks.
    enum Assessment: Equatable, Sendable {
        case insufficient, irregular, interrupted, lostContact, poorSignal, available(Double)

        var value: Double? {
            if case .available(let value) = self { return value }
            return nil
        }

        func reason(_ l: AppLocalization) -> String? {
            switch self {
            case .available: nil
            case .insufficient: l.text("Waiting for 30 seconds of usable RR intervals.")
            case .irregular: l.text("RR intervals vary too much for a reliable estimate.")
            case .interrupted: l.text("Measurement interrupted. Waiting for fresh intervals.")
            case .lostContact: l.text("Skin contact lost. Check the strap.")
            case .poorSignal: l.text("Low signal quality. Waiting for a clean window.")
            }
        }
    }

    static func rmssd(_ intervals: [Int]) -> Double? { assess(intervals).value }

    static func assess(_ intervals: [Int]) -> Assessment {
        var milliseconds = 0
        var count = 0
        var squaredDifferences = 0.0
        var newer: Int?
        for interval in intervals.suffix(capacity).reversed() {
            guard (300...2000).contains(interval) else { return .irregular }
            if let newer {
                let difference = newer - interval
                guard abs(difference) * 5 <= interval else { return .irregular }
                squaredDifferences += Double(difference * difference)
            }
            milliseconds += interval
            count += 1
            if milliseconds >= minimumDuration {
                return .available(sqrt(squaredDifferences / Double(count - 1)))
            }
            newer = interval
        }
        return .insufficient
    }
}
