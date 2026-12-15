import Foundation

/// Symmetric 11-tap Kaiser FIR (beta 5, 38 Hz design frequency at 130 Hz).
/// Experimental preview only. Never extrapolate, shift or bridge samples.
nonisolated enum ECGPreviewFIR {
    private static let weights = [0.0005598084117, 0.01247280712794, -0.03077817212421,
                                  -0.05573986632322, 0.28091294167955, 0.58514496245648]
    static let radius = weights.count - 1

    static func apply(_ samples: [ECGPlotSample]) -> [ECGPlotSample] {
        var result = samples
        var run = 0
        for i in samples.indices {
            guard samples[i].voltage(showRaw: false) != nil else { run = 0; continue }
            if i > 0, !ECGPlotGeometry.contiguous(samples[i-1].timestamp, samples[i].timestamp) { run = 0 }
            run += 1
            guard run >= 2 * radius + 1 else { continue }
            let center = i - radius
            let sample = samples[center]
            // All 11 values in this run were checked above.
            var value = sample.baselineRemoved! * weights[radius]
            for j in 0..<radius {
                let left = samples[i - 2 * radius + j].baselineRemoved!
                let right = samples[i - j].baselineRemoved!
                value += weights[j] * (left + right)
            }
            result[center] = ECGPlotSample(timestamp: sample.timestamp, raw: sample.raw, baselineRemoved: value)
        }
        return result
    }
}

nonisolated struct ECGProbe {
    let timestamp: UInt64
    let voltage: Double?

    /// Never snap across a missing measurement. Half the nominal period is
    /// approximately 4 ms with the recorder's integer timestamp precision.
    init(time: Double, samples: [ECGPlotSample], raw: Bool) {
        let target = UInt64(max(0, time.rounded()))
        let closest = samples.min { abs(Double($0.timestamp) - time) < abs(Double($1.timestamp) - time) }
        if let closest, abs(Double(closest.timestamp) - time) <= 4 {
            timestamp = closest.timestamp
            voltage = closest.voltage(showRaw: raw)
        } else {
            timestamp = target
            voltage = nil
        }
    }
}

/// A conservative indication of persistent high-frequency interference, not a
/// rhythm classifier. One narrow QRS or a single transient cannot trip it.
nonisolated enum ECGInterference {
    static func sustained(_ samples: [ECGPlotSample], before end: Double) -> Bool {
        var counts = [0, 0, 0]
        var reversals = counts
        var previous: ECGPlotSample?
        var lastDelta = 0.0
        for sample in samples where Double(sample.timestamp) >= end - 3000 && Double(sample.timestamp) < end {
            guard let value = sample.voltage(showRaw: true) else { return false }
            let second = min(2, Int((end - Double(sample.timestamp)) / 1000))
            counts[second] += 1
            if let previous, let prior = previous.raw {
                guard ECGPlotGeometry.contiguous(previous.timestamp, sample.timestamp) else { return false }
                let delta = value - prior
                if delta * lastDelta < 0 && min(abs(delta), abs(lastDelta)) > 150 { reversals[second] += 1 }
                lastDelta = delta
            }
            previous = sample
        }
        return counts.indices.allSatisfy { counts[$0] >= 120 && reversals[$0] > counts[$0] / 3 }
    }
}
