import Foundation
import SwiftUI

/// A display heuristic over raw microvolts. Never modifies the sample flags.
nonisolated enum SignalQuality: String, Codable, Sendable {
    case unknown, good, reduced, low

    func label(_ l: AppLocalization) -> String {
        switch self {
        case .unknown: l.text("Unknown quality")
        case .good: l.text("Good signal")
        case .reduced: l.text("Reduced quality")
        case .low: l.text("Low quality")
        }
    }

    var tint: Color {
        switch self {
        case .unknown: .secondary
        case .good: .green
        case .reduced: .orange
        case .low: .red
        }
    }
}

nonisolated struct QualitySegment: Sendable {
    enum Issue: String, Sendable {
        case missing, gap, flagged, contact, flat, amplitude, baseline, noise, insufficient
    }
    let range: Range<UInt64>
    let quality: SignalQuality
    let issue: Issue?
    let minimum: Int32?
    let maximum: Int32?
}

/// Use the same one-second assessment during capture and offline. Mean baseline
/// changes are measured over ~150 ms to avoid treating every narrow peak as motion.
nonisolated struct SignalWindow {
    private var first: UInt64?
    private var previous: UInt64?
    private var minimum = Int32.max
    private var maximum = Int32.min
    private var count = 0
    private var prior = 0.0
    private var slope = 0.0
    private var reversals = 0
    private var blockSum = 0.0
    private var blockMin = Double.infinity
    private var blockMax = -Double.infinity
    private var gap = false
    private var flagged = false

    // Keep only the last timestamp across a window boundary. A missing
    // tick can otherwise fall between two apparently complete seconds.
    func next() -> SignalWindow {
        var result = SignalWindow()
        if first != nil { result.previous = previous }
        return result
    }

    mutating func add(_ sample: ECGSample) {
        if let previous, !ECGPlotGeometry.contiguous(previous, sample.timestamp) { gap = true }
        previous = sample.timestamp
        if first == nil { first = sample.timestamp }
        if sample.isCorrupt { flagged = true; return }
        let v = Double(sample.microVolts)
        minimum = min(minimum, sample.microVolts)
        maximum = max(maximum, sample.microVolts)
        let delta = v - prior
        if count >= 2, delta * slope < 0, min(abs(delta), abs(slope)) > 150 { reversals += 1 }
        slope = delta
        prior = v
        count += 1
        blockSum += v
        if count.isMultiple(of: 20) {
            blockMin = min(blockMin, blockSum / 20)
            blockMax = max(blockMax, blockSum / 20)
            blockSum = 0
        }
    }

    func segment(_ range: Range<UInt64>, contactLost: Bool = false) -> QualitySegment {
        func result(_ grade: SignalQuality, _ issue: QualitySegment.Issue? = nil) -> QualitySegment {
            QualitySegment(range: range, quality: grade, issue: issue,
                           minimum: count > 0 ? minimum : nil, maximum: count > 0 ? maximum : nil)
        }
        guard let first, let previous else { return result(.unknown, .missing) }
        if flagged { return result(.low, .flagged) }
        if contactLost { return result(.low, .contact) }
        if gap || first - range.lowerBound > 12 || range.upperBound - previous > 12 { return result(.low, .gap) }
        let peak = max(abs(Double(minimum)), abs(Double(maximum)))
        if peak > 7500 { return result(.low, .amplitude) }
        if blockMax - blockMin > 2500 { return result(.low, .baseline) }
        if count < 65 { return result(.unknown, .insufficient) }
        if Double(maximum) - Double(minimum) < 25 { return result(.low, .flat) }
        if reversals > count / 3 { return result(.low, .noise) }
        if reversals > count / 10 { return result(.reduced, .noise) }
        if peak > 3500 { return result(.reduced, .amplitude) }
        if blockMax - blockMin > 800 { return result(.reduced, .baseline) }
        return result(.good)
    }
}

nonisolated struct LiveSignalQuality {
    private var start: UInt64?
    private var window = SignalWindow()

    mutating func receive(_ sample: ECGSample) -> SignalQuality? {
        var result: SignalQuality?
        if let start, sample.timestamp >= start, sample.timestamp - start >= 1000 {
            result = window.segment(start..<(start + 1000)).quality
            window = window.next()
            self.start = nil
        }
        if start == nil { start = sample.timestamp }
        window.add(sample)
        return result
    }
}

nonisolated struct QualityTimeline: Sendable {
    let segments: [QualitySegment]

    init(ecg: [ECGSample], hr: [HRSample], range: Range<UInt64>) {
        var result: [QualitySegment] = []
        var start = range.lowerBound
        var i = 0, j = 0
        var window = SignalWindow()
        while start < range.upperBound {
            // Coalesce empty seconds instead of allocating unbounded arrays
            // when a recording contains a long outage or an invalid clock.
            let next = i < ecg.count ? min(range.upperBound, ecg[i].timestamp) : range.upperBound
            let empty = next > start ? (next - start) / 1000 : 0
            let end = start + min(max(1, empty) * 1000, range.upperBound - start)
            while i < ecg.count, ecg[i].timestamp < end {
                if ecg[i].timestamp >= start { window.add(ecg[i]) }
                i += 1
            }
            var lost = false
            while j < hr.count, hr[j].timestamp < end {
                if hr[j].timestamp >= start && hr[j].contact == .lost { lost = true }
                j += 1
            }
            result.append(window.segment(start..<end, contactLost: lost))
            window = window.next()
            start = end
        }
        segments = result
    }

    func quality(in range: Range<UInt64>) -> SignalQuality {
        guard let first = segments.first, let last = segments.last, !range.isEmpty,
              range.lowerBound >= first.range.lowerBound, range.upperBound <= last.range.upperBound else { return .unknown }
        let indices = ECGWindow.indices(in: segments, from: range.lowerBound + 1, to: range.upperBound,
                                        timestamp: { $0.range.lowerBound })
        let slice = segments[max(indices.lowerBound - 1, 0)..<indices.upperBound]
        if slice.contains(where: { $0.quality == .low }) { return .low }
        if slice.contains(where: { $0.quality == .unknown }) { return .unknown }
        return slice.contains(where: { $0.quality == .reduced }) ? .reduced : .good
    }
}
