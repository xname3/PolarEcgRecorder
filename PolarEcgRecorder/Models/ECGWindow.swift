import Foundation

nonisolated public enum ECGWindow {
    /// Lower-bound search avoids rescanning a long recording on every slider change.
    public static func indices(in samples: [ECGSample], from start: UInt64, to end: UInt64) -> Range<Int> {
        indices(in: samples, from: start, to: end, timestamp: \.timestamp)
    }

    static func indices<Sample>(in samples: [Sample], from start: UInt64, to end: UInt64,
                                timestamp: (Sample) -> UInt64) -> Range<Int> {
        func lowerBound(_ limit: UInt64) -> Int {
            var low = 0
            var high = samples.count
            while low < high {
                let middle = (low + high) / 2
                if timestamp(samples[middle]) < limit { low = middle + 1 }
                else { high = middle }
            }
            return low
        }
        let lower = lowerBound(start)
        return lower..<max(lower, lowerBound(end))
    }
}
