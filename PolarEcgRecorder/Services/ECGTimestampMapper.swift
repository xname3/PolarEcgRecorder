import Foundation

/// The H10 clock is relative to a different epoch. Anchor the newest sample of the
/// first packet to its reception time and retain the device's sample spacing.
nonisolated struct ECGTimestampMapper {
    private var anchorSensor: UInt64?
    private var anchorWall: Double = 0
    private var lastSensor: UInt64?
    private var possibleReset: UInt64?

    /// Validate a complete H10 packet before publishing readiness or feeding any
    /// sink. Old packets cannot move the watchdog forward or reset the time anchor.
    /// After a battery change a restarted sensor clock needs two advancing packets.
    mutating func admit(
        _ ticks: [UInt64], receivedAt: Date, previousStreamEnd: UInt64?
    ) -> [UInt64]? {
        guard let first = ticks.first, let newest = ticks.last,
              zip(ticks, ticks.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
        if let lastSensor {
            guard first > lastSensor else { return nil }
        } else {
            guard newest > first else { return nil }
            if let previousStreamEnd, first <= previousStreamEnd {
                guard newest < previousStreamEnd else { return nil }
                guard let possibleReset, first > possibleReset else {
                    self.possibleReset = newest
                    return nil
                }
            }
        }
        var candidate = self
        let mapped = candidate.map(ticks, receivedAt: receivedAt)
        guard let end = mapped.last,
              abs(receivedAt.timeIntervalSince1970 - Double(end) / 1000) <= 5 else { return nil }
        self = candidate
        return mapped
    }

    mutating func map(_ timestamps: [UInt64], receivedAt: Date) -> [UInt64] {
        guard let newest = timestamps.last else { return [] }
        if anchorSensor == nil || (lastSensor.map { newest < $0 } ?? false) {
            anchorSensor = newest
            anchorWall = receivedAt.timeIntervalSince1970 * 1000
        }
        lastSensor = newest
        let anchor = anchorSensor!
        return timestamps.map {
            let delta = $0 >= anchor ? Double($0 - anchor) : -Double(anchor - $0)
            return UInt64(max(0, anchorWall + delta / 1_000_000))
        }
    }
}
