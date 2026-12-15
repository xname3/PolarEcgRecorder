import Foundation

nonisolated enum RecordingPolicy {
    static let preEventSeconds: TimeInterval = 30
    static let postEventSeconds: TimeInterval = 15
    static let continuousPartSeconds: TimeInterval = 3600
    // Allow the final Bluetooth packet to arrive before closing a completed clip.
    static let eventDrainSeconds: TimeInterval = 5
}

nonisolated public enum RecordingMode: Sendable {
    case continuous
    case event
}

nonisolated struct EventCaptureWindow {
    let start: UInt64
    private(set) var end: UInt64

    init(markedAt timestamp: UInt64) {
        let before = UInt64(RecordingPolicy.preEventSeconds * 1000)
        start = timestamp >= before ? timestamp - before : 0
        end = timestamp + UInt64(RecordingPolicy.postEventSeconds * 1000)
    }

    mutating func extend(markedAt timestamp: UInt64) {
        end = max(end, timestamp + UInt64(RecordingPolicy.postEventSeconds * 1000))
    }

    var drainDeadline: UInt64 { end + UInt64(RecordingPolicy.eventDrainSeconds * 1000) }

    func contains(_ timestamp: UInt64) -> Bool { timestamp >= start && timestamp < end }
}

/// A half-open interval prevents a delayed packet from adding a sample to a
/// recording that ended at an exact hour boundary.
nonisolated struct ContinuousWindow {
    let start: UInt64
    let end: UInt64?

    init(startedAt: Date, duration: TimeInterval?) {
        start = startedAt.epochMilliseconds
        end = duration.map { startedAt.addingTimeInterval($0).epochMilliseconds }
    }

    enum Phase { case recording, draining, closed }

    func phase(at now: Date) -> Phase {
        guard let end, now.epochMilliseconds >= end else { return .recording }
        let elapsed = now.epochMilliseconds - end
        return elapsed < UInt64(RecordingPolicy.eventDrainSeconds * 1000) ? .draining : .closed
    }

    func contains(_ timestamp: UInt64) -> Bool {
        timestamp >= start && (end.map { timestamp < $0 } ?? true)
    }
}

extension Date {
    nonisolated var epochMilliseconds: UInt64 {
        UInt64(max(0, (timeIntervalSince1970 * 1000).rounded(.down)))
    }
}
