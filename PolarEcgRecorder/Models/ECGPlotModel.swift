import Foundation

/// Display transport retains measurement time and both signal representations.
/// A nil voltage represents a flagged sample, never a zero-valued ECG.
nonisolated struct ECGPlotSample: Sendable {
    let timestamp: UInt64
    let raw: Double?
    let baselineRemoved: Double?

    func voltage(showRaw: Bool) -> Double? {
        let value = showRaw ? raw : baselineRemoved
        return value.flatMap { $0.isFinite ? $0 : nil }
    }
}

nonisolated enum ECGDisplayMode: String, CaseIterable {
    case raw, baseline, smoothed

    func title(in language: AppLocalization) -> String {
        switch self {
        case .raw: language.text("Raw")
        case .baseline: language.text("Stabilized")
        case .smoothed: language.text("Smoothed")
        }
    }

    /// Smooth only a display copy. The centered three-point kernel preserves
    /// timing and never uses a neighbor beyond a break or flagged sample.
    func preview(_ samples: [ECGPlotSample], gentle: Bool = false) -> [ECGPlotSample] {
        guard self == .smoothed, samples.count > 2 else { return samples }
        if gentle { return ECGPreviewFIR.apply(samples) }
        var result = samples
        for index in 1..<(samples.count - 1) {
            let left = samples[index - 1]
            let center = samples[index]
            let right = samples[index + 1]
            guard ECGPlotGeometry.contiguous(left.timestamp, center.timestamp),
                  ECGPlotGeometry.contiguous(center.timestamp, right.timestamp),
                  let a = left.voltage(showRaw: false),
                  let b = center.voltage(showRaw: false),
                  let c = right.voltage(showRaw: false) else { continue }
            result[index] = ECGPlotSample(timestamp: center.timestamp, raw: center.raw,
                                          baselineRemoved: (a + 2 * b + c) / 4)
        }
        return result
    }
}

nonisolated enum ECGViewingWindow: Int, CaseIterable {
    case detail = 1, pair = 2, short = 5, medium = 10, long = 15, event = 45
    var milliseconds: Double { Double(rawValue * 1000) }

    func zoomed(by factor: Double) -> Self {
        let target = Double(rawValue) / factor
        if self == .event && target > 30 { return .event }
        if target < 1.5 { return .detail }
        if target < 3.5 { return .pair }
        if target < 7.5 { return .short }
        if target < 12.5 { return .medium }
        return .long
    }
}

nonisolated enum ECGPlotRange: String, CaseIterable {
    case automatic, one, oneHalf, two, twoHalf, three, five

    var label: String {
        guard let amplitude else { return AppLocalization.current.text("Auto") }
        let l = AppLocalization.current
        return String(format: l.text("±%g mV"), locale: l.locale, amplitude / 1000)
    }
    var amplitude: Double? {
        switch self {
        case .automatic: nil
        case .one: 1000
        case .oneHalf: 1500
        case .two: 2000
        case .twoHalf: 2500
        case .three: 3000
        case .five: 5000
        }
    }
    static func fitting(_ samples: [ECGPlotSample], showRaw: Bool, since: Double = 0, until: Double = .infinity) -> Double {
        var peak = 0.0
        for sample in samples where Double(sample.timestamp) >= since && Double(sample.timestamp) < until {
            peak = max(peak, abs(sample.voltage(showRaw: showRaw) ?? 0))
        }
        return max(1000, ceil((peak + 100) / 500) * 500)
    }
}

/// The waveform, grid and scale labels use the same divisions in both orientations.
nonisolated struct ECGPlotGrid {
    static let majorMilliseconds = 200.0
    let window: ECGViewingWindow
    let amplitude: Double
    let square: Bool

    var majorMicroVolts: Double {
        square ? 500 : ECGPlotGeometry.gridStep(amplitude: amplitude)
    }

    func size(in bounds: CGSize) -> CGSize {
        guard square else { return bounds }
        let columns = window.milliseconds / Self.majorMilliseconds
        let rows = 2 * amplitude / majorMicroVolts
        let side = min(bounds.width / columns, bounds.height / rows)
        return CGSize(width: columns * side, height: rows * side)
    }
}

nonisolated struct ECGPlotVertex {
    let x: Double
    let y: Double
    let startsSegment: Bool
}

nonisolated enum ECGPlotGeometry {
    /// At 130 Hz the normal spacing is 7–8 ms after timestamp conversion.
    /// A 15 ms separation already represents one missing measurement.
    static func contiguous(_ previous: UInt64, _ current: UInt64) -> Bool {
        current > previous && current - previous <= 12
    }

    /// Normalized coordinates. Keep every sample, including narrow peaks; clip at
    /// the drawing boundary rather than clamping voltages into artificial flats.
    static func vertices(_ samples: [ECGPlotSample], start: Double, duration: Double,
                         amplitude: Double, showRaw: Bool) -> [ECGPlotVertex] {
        guard duration > 0, amplitude > 0, amplitude.isFinite else { return [] }
        var previous: UInt64?
        var result: [ECGPlotVertex] = []
        result.reserveCapacity(samples.count)
        for sample in samples {
            let time = Double(sample.timestamp)
            guard time >= start, time < start + duration else { previous = nil; continue }
            guard let value = sample.voltage(showRaw: showRaw) else { previous = nil; continue }
            let connected = previous.map { contiguous($0, sample.timestamp) } ?? false
            result.append(ECGPlotVertex(x: (time - start) / duration,
                                        y: 0.5 - value / (2 * amplitude), startsSegment: !connected))
            previous = sample.timestamp
        }
        return result
    }

    static func gridStep(amplitude: Double) -> Double {
        // At least 0.5 mV, with at most ten major vertical divisions.
        let target = max(500, amplitude / 5)
        let decade = pow(10, floor(log10(target)))
        return [1.0, 2.0, 5.0, 10.0].first { $0 * decade >= target }! * decade
    }
}

/// Retain a short review history independent of the recorder's raw buffer. A fixed
/// 200 ms display delay absorbs normal packet batching without changing speed.
/// Delayed/missing packets leave their actual time interval blank.
nonisolated struct ECGLiveWindow {
    static let displayDelay = 200.0
    static let reviewDuration = RecordingPolicy.preEventSeconds * 1000
    static let sampleLimit = 4_224
    private(set) var samples: [ECGPlotSample] = []
    private var anchorTimestamp: Double?
    private var anchorUptime = 0.0
    private var lastTimestamp: UInt64?
    private(set) var automaticAmplitude = 1000.0
    private var scaleChangedAt = 0.0

    func end(at uptime: Double) -> Double? {
        anchorTimestamp.map { $0 + max(0, uptime - anchorUptime) * 1000 - Self.displayDelay }
    }

    mutating func append(_ batch: [ECGPlotSample], at uptime: Double, showRaw: Bool,
                         visible: ECGViewingWindow = .short) {
        guard let newest = batch.last else { return }
        if let first = batch.first, let lastTimestamp, first.timestamp < lastTimestamp {
            // A timestamp reset must not join two time domains.
            self = Self()
        }
        if anchorTimestamp == nil {
            anchorTimestamp = Double(newest.timestamp); anchorUptime = uptime
        }
        for sample in batch {
            if let lastTimestamp, sample.timestamp <= lastTimestamp { continue }
            samples.append(sample); lastTimestamp = sample.timestamp
        }
        let oldest = (end(at: uptime) ?? 0) - Self.reviewDuration - 1000
        samples.removeAll { Double($0.timestamp) < oldest }
        // Defensive cap also bounds memory if a malformed source runs ahead.
        if samples.count > Self.sampleLimit { samples.removeFirst(samples.count - Self.sampleLimit) }
        updateScale(at: uptime, showRaw: showRaw, visible: visible)
    }

    mutating func updateScale(at uptime: Double, showRaw: Bool, visible: ECGViewingWindow = .short, reset: Bool = false) {
        guard let end = end(at: uptime) else { return }
        let needed = ECGPlotRange.fitting(samples, showRaw: showRaw, since: end - visible.milliseconds, until: end)
        if reset || needed > automaticAmplitude || (needed < automaticAmplitude && uptime - scaleChangedAt >= 8) {
            automaticAmplitude = needed; scaleChangedAt = uptime
        }
    }
}

/// A fixed copy of the displayed timeline. Incoming packets and button presses
/// continue to update the live window while a finger moves over this snapshot.
nonisolated struct ECGSnapshot {
    let samples: [ECGPlotSample]
    let marks: [UInt64]
    let end: Double
    var center: Double
    var window: ECGViewingWindow

    var start: Double {
        let earliest = max(end - ECGLiveWindow.reviewDuration, Double(samples.first?.timestamp ?? 0))
        return min(end - window.milliseconds, max(earliest, center - window.milliseconds / 2))
    }

    var rightEdge: Double { start + window.milliseconds }

    mutating func zoom(to span: ECGViewingWindow, around time: Double? = nil) {
        center = time ?? (start + window.milliseconds / 2)
        window = span
    }

    /// Translation is measured from the beginning of the gesture, in plot widths.
    /// Only a deliberate swipe towards newer data can return to live scrolling.
    mutating func pan(from origin: Double, fraction: Double) -> Bool {
        let next = origin - fraction * window.milliseconds
        center = next + window.milliseconds / 2
        return fraction < 0 && next >= end - window.milliseconds
    }
}

nonisolated struct ECGRecordingViewport {
    let origin: UInt64
    let end: UInt64
    let window: ECGViewingWindow

    init(samples: [ECGSample], events: [UInt64], window: ECGViewingWindow = .medium, isEventClip: Bool = false) {
        self.window = window
        var first = events.min()
        var last = events.max()
        if isEventClip, let start = first, let finish = last {
            let before = UInt64(RecordingPolicy.preEventSeconds * 1000)
            let after = UInt64(RecordingPolicy.postEventSeconds * 1000)
            first = start >= before ? start - before : 0
            last = min(finish, UInt64.max - after) + after
        }
        let initial = samples.first?.timestamp ?? first ?? 0
        origin = min(initial, first ?? initial)
        end = max(samples.last?.timestamp ?? origin, last ?? origin)
    }
    var duration: Double { Double(end - origin) / 1000 }
    // Include the last sample/event in a half-open drawing interval.
    var maximumOffset: Double { max(0, duration + 0.001 - Double(window.rawValue)) }
    func clamped(_ offset: Double) -> Double { min(maximumOffset, max(0, offset)) }

    func keepingCenter(at offset: Double, from previous: ECGViewingWindow) -> Double {
        clamped(offset + Double(previous.rawValue - window.rawValue) / 2)
    }

    func eventOffset(for mark: UInt64) -> Double {
        let lead = window == .event ? RecordingPolicy.preEventSeconds : 10
        return clamped((Double(mark) - Double(origin)) / 1000 - lead)
    }

    func offset(for event: UInt64) -> Double {
        clamped((Double(event) - Double(origin)) / 1000 - Double(window.rawValue) / 2)
    }
}
