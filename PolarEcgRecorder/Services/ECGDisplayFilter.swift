import Foundation

/// Causal second-order 0.67 Hz high-pass at 130 Hz, used for display only.
/// Raw voltages are never changed in storage.
nonisolated struct ECGDisplayFilter {
    private let b0: Double
    private let b1: Double
    private let b2: Double
    private let a1: Double
    private let a2: Double
    private var w1 = 0.0
    private var w2 = 0.0
    private var reference: Double?
    private var previousTimestamp: UInt64?

    init(sampleRate: Double = 130, cutoff: Double = 0.67) {
        let omega = tan(.pi * cutoff / sampleRate)
        let denominator = 1 + sqrt(2) * omega + omega * omega
        b0 = 1 / denominator; b1 = -2 / denominator; b2 = 1 / denominator
        a1 = 2 * (omega * omega - 1) / denominator
        a2 = (1 - sqrt(2) * omega + omega * omega) / denominator
    }

    mutating func process(_ sample: ECGSample) -> Double? {
        if let previousTimestamp, !ECGPlotGeometry.contiguous(previousTimestamp, sample.timestamp) {
            reset()
        }
        guard !sample.isCorrupt else { reset(); return nil }
        previousTimestamp = sample.timestamp
        return step(Double(sample.microVolts))
    }

    fileprivate mutating func step(_ voltage: Double) -> Double {
        if reference == nil { reference = voltage }
        let w0 = voltage - reference! - a1 * w1 - a2 * w2
        let output = b0 * w0 + b1 * w1 + b2 * w2
        w2 = w1; w1 = w0
        return output
    }

    private mutating func reset() {
        w1 = 0; w2 = 0; reference = nil; previousTimestamp = nil
    }
}

/// Offline only. Process the entire uninterrupted run in both directions.
/// Even reflection keeps an endpoint peak from becoming the initial DC level.
/// No reflected samples leave this function.
nonisolated enum RecordedECGFilter {
    static let contextMilliseconds: UInt64 = 4_000
    private static let rate = 130.0
    // Compensate for squaring the single-pass magnitude, including bilinear warping.
    private static let cutoff = rate / .pi * atan(tan(.pi * 0.67 / rate) * pow(sqrt(2.0) - 1, 0.25))

    static func values(_ samples: [ECGSample]) -> [Double] {
        var result = samples.map { $0.isCorrupt ? Double.nan : Double($0.microVolts) }
        var start = 0
        while start < samples.count {
            if samples[start].isCorrupt { start += 1; continue }
            var end = start + 1
            while end < samples.count, !samples[end].isCorrupt,
                  ECGPlotGeometry.contiguous(samples[end - 1].timestamp, samples[end].timestamp) {
                end += 1
            }
            // With less than one second the baseline estimate is unreliable.
            if end - start >= Int(rate) {
                let padding = min(end - start - 1, Int(rate) * 4)
                var pass = ECGDisplayFilter(sampleRate: rate, cutoff: cutoff)
                for i in stride(from: start + padding, through: start + 1, by: -1) {
                    _ = pass.step(result[i])
                }
                var reverseSeed = [Double]()
                for i in start..<end { result[i] = pass.step(result[i]) }
                for n in 1...padding {
                    reverseSeed.append(pass.step(Double(samples[end - 1 - n].microVolts)))
                }
                pass = ECGDisplayFilter(sampleRate: rate, cutoff: cutoff)
                for value in reverseSeed.reversed() { _ = pass.step(value) }
                for i in (start..<end).reversed() { result[i] = pass.step(result[i]) }
            }
            start = end
        }
        return result
    }
}
