import Foundation

/// Only admitted ECG packets move this deadline. Pulse, battery and connection
/// callbacks are intentionally independent of waveform availability.
nonisolated struct H10SignalWatchdog {
    private(set) var lastPacket: ContinuousClock.Instant?
    var deadline: ContinuousClock.Instant? { lastPacket.map { $0 + .seconds(5) } }

    mutating func receive(at instant: ContinuousClock.Instant) {
        lastPacket = instant
    }

    func isFresh(at instant: ContinuousClock.Instant) -> Bool {
        guard let deadline else { return false }
        return instant < deadline
    }
}

/// One policy snapshot for each interruption. Changing settings affects the next interruption.
nonisolated struct H10RecoveryPolicy: Equatable, Sendable {
    static let retryKey = "h10RetrySeconds"
    static let windowKey = "h10RecoveryMinutes"
    static let alertKey = "h10InterruptionAlert"
    static let strapKey = "LastPolarDeviceID"
    static let defaultRetrySeconds = 30
    static let defaultWindowMinutes = 15
    static let retryOptions = [15, 30, 45, 60, 90, 120]
    static let windowOptions = [1, 5, 10, 15, 30, 60, 120, 240, 360, 480]

    let interval: Duration
    let window: Duration

    init(retrySeconds: Int, windowMinutes: Int) {
        let minutes = min(480, max(1, windowMinutes))
        window = .seconds(minutes * 60)
        interval = .seconds(max(15, retrySeconds))
    }

    init(defaults: UserDefaults = .standard) {
        self.init(
            retrySeconds: defaults.object(forKey: Self.retryKey) as? Int ?? Self.defaultRetrySeconds,
            windowMinutes: defaults.object(forKey: Self.windowKey) as? Int ?? Self.defaultWindowMinutes
        )
    }
}

/// The clock advances while iOS suspends the app. A Bluetooth callback or a
/// failed attempt must never restart the budget for an ongoing ECG interruption.
nonisolated struct H10Recovery: Sendable {
    typealias Instant = ContinuousClock.Instant
    enum Action: Equatable {
        case connect
        case wait(until: Instant)
        case expire
    }

    let id = UUID()
    let sensorID: String
    let started: Instant
    let deadline: Instant
    private let interval: Duration
    private(set) var nextAttempt: Instant

    init(sensorID: String, started: Instant, policy: H10RecoveryPolicy) {
        self.sensorID = sensorID
        self.started = started
        self.deadline = started + policy.window
        self.interval = policy.interval
        self.nextAttempt = started
    }

    mutating func advance(at now: Instant, canConnect: Bool) -> Action {
        if now >= deadline { return .expire }
        guard canConnect else { return .wait(until: deadline) }
        guard now >= nextAttempt else { return .wait(until: min(nextAttempt, deadline)) }
        nextAttempt = now + interval
        return .connect
    }
}
