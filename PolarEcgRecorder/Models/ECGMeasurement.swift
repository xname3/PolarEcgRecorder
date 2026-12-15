import Foundation

nonisolated struct ECGMeasurement: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        let time: UInt64
        let microVolts: Int32

        init(_ sample: ECGSample) {
            time = sample.timestamp
            microVolts = sample.microVolts
        }
    }

    let a: Point
    let b: Point
    var duration: UInt64 { b.time - a.time }
    var difference: Int64 { Int64(b.microVolts) - Int64(a.microVolts) }

    init?(_ first: Point?, _ second: Point?) {
        guard let first, let second, first.time != second.time else { return nil }
        (a, b) = first.time < second.time ? (first, second) : (second, first)
    }

    func contained(in range: Range<UInt64>) -> Bool { range.contains(a.time) && range.contains(b.time) }

    func label(_ l: AppLocalization) -> String {
        String(format: l.text("Δt %lld ms · ΔV %+.3f mV"), locale: l.locale, Int64(duration), Double(difference) / 1000)
    }
}

/// Cursor indices always refer to the unmodified, ordered samples. Never snap
/// across a missing tick or interpolate a voltage when the user taps a gap.
nonisolated struct ECGCalipers {
    var first: Int?
    var second: Int?
    var selectingB = false
    var snap = false

    func point(_ b: Bool, in samples: [ECGSample]) -> ECGMeasurement.Point? {
        guard let index = b ? second : first, samples.indices.contains(index), !samples[index].isCorrupt else { return nil }
        return ECGMeasurement.Point(samples[index])
    }

    func measurement(in samples: [ECGSample]) -> ECGMeasurement? {
        ECGMeasurement(point(false, in: samples), point(true, in: samples))
    }

    mutating func place(at time: UInt64, samples: [ECGSample]) {
        let near = ECGWindow.indices(in: samples, from: time - min(time, 4), to: time + min(UInt64.max - time, 5))
        func distance(_ i: Int) -> Double { abs(Double(samples[i].timestamp) - Double(time)) }
        guard var index = near.min(by: { distance($0) < distance($1) }), !samples[index].isCorrupt else { return }
        if snap {
            var extrema: [Int] = []
            for direction in [-1, 1] {
                for step in 0...6 {
                    let k = index + direction * step
                    guard k > 0, k + 1 < samples.count, !samples[k].isCorrupt, !samples[k-1].isCorrupt, !samples[k+1].isCorrupt,
                          ECGPlotGeometry.contiguous(samples[k-1].timestamp, samples[k].timestamp),
                          ECGPlotGeometry.contiguous(samples[k].timestamp, samples[k+1].timestamp) else { break }
                    let v = samples[k].microVolts
                    let left = Int64(v) - Int64(samples[k-1].microVolts)
                    let right = Int64(v) - Int64(samples[k+1].microVolts)
                    // Skip tiny baseline ripples adjacent to a sharp peak.
                    if max(abs(left), abs(right)) >= 40 && ((left > 0 && right >= 0) || (left < 0 && right <= 0)) {
                        extrema.append(k)
                        break
                    }
                }
            }
            if let nearest = extrema.min(by: { distance($0) < distance($1) }) { index = nearest }
        }
        if selectingB { second = index }
        else { first = index; selectingB = true }
        orderPoints()
    }

    mutating func step(_ delta: Int, samples: [ECGSample]) {
        guard let index = selectingB ? second : first else { return }
        let target = index + delta
        guard samples.indices.contains(target), !samples[target].isCorrupt else { return }
        if selectingB { second = target } else { first = target }
        orderPoints()
    }

    private mutating func orderPoints() {
        if let first, let second, first > second {
            self.first = second
            self.second = first
            selectingB.toggle()
        }
    }
}
