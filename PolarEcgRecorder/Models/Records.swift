import Foundation

/// Raw recording headers are shared by capture, parsing and backup validation.
nonisolated enum RecordingCSV: String, CaseIterable {
    case ecg = "ECG", hr = "HR", rr = "HRV", events = "EVENT"

    var header: String {
        switch self {
        case .ecg: "timestamp,microvolts,event\n"
        case .hr: "timestamp,bpm,event,sensor_contact\n"
        case .rr: "timestamp,rmssd,rr_intervals_ms,sensor_contact\n"
        case .events: "timestamp\n"
        }
    }
}

// MARK: - Data models
nonisolated public struct ECGSample: Sendable {
    public let timestamp: UInt64
    public let microVolts: Int32
    public let isEvent: Bool
    public let isCorrupt: Bool

    public init(timestamp: UInt64, microVolts: Int32, isEvent: Bool, isCorrupt: Bool = false) {
        self.timestamp = timestamp
        self.microVolts = microVolts
        self.isEvent = isEvent
        self.isCorrupt = isCorrupt
    }
}

/// Unknown means the sensor did not report contact status.
nonisolated public enum SensorContact: String, Sendable {
    case detected, lost, unknown

    init(_ detected: Bool?) {
        switch detected {
        case true: self = .detected
        case false: self = .lost
        case nil: self = .unknown
        }
    }
}

/// One notification follows the same path through live and buffered capture.
/// The strap's values are retained even when contact invalidates the estimate.
nonisolated struct HeartRatePacket: Sendable {
    let timestamp: UInt64
    let bpm: UInt8
    let rrIntervals: [Int]
    let rmssd: Double?
    let contact: SensorContact

    init(timestamp: UInt64, bpm: UInt8, rrIntervals: [Int] = [], rmssd: Double? = nil,
         contact: SensorContact = .unknown) {
        self.timestamp = timestamp
        self.bpm = bpm
        self.rrIntervals = rrIntervals
        self.rmssd = contact == .lost || bpm == 0 ? nil : rmssd
        self.contact = contact
    }
}

nonisolated public struct HRSample: Sendable {
    public let timestamp: UInt64
    public let bpm: UInt8
    public let contact: SensorContact
    var isUsable: Bool { bpm > 0 && contact != .lost }

    public init(timestamp: UInt64, bpm: UInt8, contact: SensorContact = .unknown) {
        self.timestamp = timestamp
        self.bpm = bpm
        self.contact = contact
    }
}

nonisolated public struct HRVSample: Sendable {
    public let timestamp: UInt64
    public let rmssd: Double?
    public let rrIntervals: [Int]
    public let contact: SensorContact

    public init(timestamp: UInt64, rmssd: Double?, rrIntervals: [Int], contact: SensorContact = .unknown) {
        self.timestamp = timestamp
        self.rmssd = contact == .lost ? nil : rmssd
        self.rrIntervals = rrIntervals
        self.contact = contact
    }
}
