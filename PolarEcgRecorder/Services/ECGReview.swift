import Foundation

/// Offline observations only. An interval is the distance between two selected
/// deflections, not a diagnosis or proof that no other beat occurred.
nonisolated struct ECGReview: Sendable {
    struct Peak: Sendable {
        let time: UInt64
        let microVolts: Int32
        let quality: SignalQuality
        let separation: Int?
    }

    struct Interval: Identifiable, Sendable {
        enum Kind: String, Sendable { case long, short, shortLong, mismatch }
        let start: UInt64
        let end: UInt64
        let kind: Kind
        let typical: Int
        let sensor: Int?
        var id: UInt64 { end }
        var duration: Int { Int(end - start) }
    }

    let timeline: QualityTimeline
    let peaks: [Peak]
    let intervals: [Interval]
    let timing: [RRAlignment]

    init(ecg: [ECGSample], hr: [HRSample], rr: [HRVSample], range: Range<UInt64>, experimental: Bool) {
        timeline = QualityTimeline(ecg: ecg, hr: hr, range: range)
        peaks = experimental ? Self.detect(ecg, timeline) : []
        timing = experimental ? RRAlignment.align(rr, peaks: peaks, range: range) : []
        intervals = Self.unusual(peaks, timing)
    }

    /// Require a localized, steep deflection with a return towards baseline.
    /// Keep a consistent fiducial on biphasic deflections. The second lobe
    /// can be taller without being the start of another interval.
    private static func detect(_ samples: [ECGSample], _ timeline: QualityTimeline) -> [Peak] {
        let radius = 8
        guard samples.count > radius * 2 else { return [] }
        var picks: [(index: Int, strength: Double, run: Int)] = []
        var run = 0
        var valid = 0
        for i in samples.indices {
            if samples[i].isCorrupt || (i > 0 && !ECGPlotGeometry.contiguous(samples[i-1].timestamp, samples[i].timestamp)) {
                valid = 0
                run += 1
            }
            if samples[i].isCorrupt { continue }
            valid += 1
            guard valid > 2 * radius else { continue }
            let k = i - radius
            let v = Double(samples[k].microVolts)
            let left = Double(samples[k-1].microVolts), right = Double(samples[k+1].microVolts)
            guard (v > left && v >= right) || (v < left && v <= right) else { continue }
            let before = v - Double(samples[k-radius].microVolts)
            let after = v - Double(samples[i].microVolts)
            let strength = min(abs(before), abs(after))
            guard before * after > 0, strength >= 280,
                  max(abs(v - Double(samples[k-3].microVolts)), abs(v - Double(samples[k+3].microVolts))) >= 220 else { continue }
            if let last = picks.last, last.run == run, samples[k].timestamp - samples[last.index].timestamp < 250 {
                let elapsed = samples[k].timestamp - samples[last.index].timestamp
                if elapsed <= 48 && last.strength >= strength * 0.5 { continue }
                if strength > last.strength { picks[picks.count - 1] = (k, strength, run) }
            } else {
                picks.append((k, strength, run))
            }
        }
        var result: [Peak] = []
        for (i, pick) in picks.enumerated() {
            let sample = samples[pick.index]
            let time = sample.timestamp
            let grade = timeline.quality(in: samples[pick.index-radius].timestamp..<(samples[pick.index+radius].timestamp))
            var separation: Int?
            if let previous = result.last, picks[i-1].run == pick.run, previous.quality == .good, grade == .good,
               time > previous.time, time - previous.time <= 3000,
               timeline.quality(in: previous.time..<time) == .good {
                separation = Int(time - previous.time)
            }
            result.append(Peak(time: time, microVolts: sample.microVolts, quality: grade, separation: separation))
        }
        return result
    }

    private static func unusual(_ peaks: [Peak], _ timing: [RRAlignment]) -> [Interval] {
        var matched: [UInt64: Int] = [:]
        for item in timing {
            if let time = item.ecgTime { matched[time] = item.duration }
        }
        var result: [Interval] = []
        for (i, peak) in peaks.enumerated() {
            guard let duration = peak.separation, i >= 3, i + 2 < peaks.count else { continue }
            var surrounding: [Int] = []
            for direction in [-1, 1] {
                for step in 1...4 {
                    let k = i + step * direction
                    guard peaks.indices.contains(k), let adjacent = peaks[k].separation else { break }
                    surrounding.append(adjacent)
                }
            }
            guard surrounding.count >= 4 else { continue }
            surrounding.sort()
            let typical = surrounding[surrounding.count / 2]
            guard surrounding.filter({ abs($0 - typical) * 5 <= typical }).count >= 4 else { continue }
            let sensor = matched[peak.time]
            let kind: Interval.Kind
            if duration * 10 >= typical * 15 {
                kind = (peaks[i-1].separation ?? typical) * 10 < typical * 7 ? .shortLong : .long
            } else if duration * 10 < typical * 7 {
                kind = .short
            } else if let sensor, abs(sensor - duration) > 40 {
                kind = .mismatch
            } else { continue }
            result.append(Interval(start: peaks[i-1].time, end: peak.time, kind: kind, typical: typical, sensor: sensor))
        }
        return result
    }
}

/// A notification may contain several durations, oldest first. Packet receipt
/// bounds the last interval, but cannot date the underlying beat precisely.
nonisolated struct RRAlignment: Sendable {
    let packetTime: UInt64
    let position: Int
    let duration: Int
    let estimatedEnd: UInt64?
    let contact: SensorContact
    var ecgTime: UInt64?
    var errorMS: Int?

    static func align(_ packets: [HRVSample], peaks: [ECGReview.Peak], range: Range<UInt64>) -> [Self] {
        var rows: [Self] = []
        for packet in packets where range.contains(packet.timestamp) {
            var end: UInt64? = packet.contact == .lost ? nil : packet.timestamp
            var group: [Self] = []
            for (index, rr) in packet.rrIntervals.enumerated().reversed() {
                if !(1...60_000).contains(rr) { end = nil }
                group.append(Self(packetTime: packet.timestamp, position: index, duration: rr,
                                  estimatedEnd: end, contact: packet.contact))
                if let time = end {
                    end = time >= UInt64(rr) && range.contains(time - UInt64(rr)) ? time - UInt64(rr) : nil
                }
            }
            rows.append(contentsOf: group.reversed())
        }
        // Only accept a unique ordered sequence. A regular train of equally
        // spaced beats is ambiguous even if one peak is close to receipt.
        var lastMatch = -1
        for i in rows.indices {
            guard let estimate = rows[i].estimatedEnd else { continue }
            let indices = ECGWindow.indices(in: peaks, from: estimate - min(estimate, 4000),
                                            to: estimate + 1, timestamp: \.time)
            var matches: [Int] = []
            for j in indices {
                guard let delta = peaks[j].separation, abs(delta - rows[i].duration) <= 100 else { continue }
                var support = 0
                for direction in [-1, 1] {
                    for step in 1...4 {
                        let p = j + step * direction, r = i + step * direction
                        guard peaks.indices.contains(p), rows.indices.contains(r),
                              let dt = peaks[p].separation, let limit = rows[r].estimatedEnd,
                              peaks[p].time <= limit, limit - peaks[p].time <= 4000,
                              abs(dt - rows[r].duration) <= 32 else { break }
                        support += 1
                    }
                }
                if support >= 3 { matches.append(j) }
            }
            if matches.count == 1, let k = matches.first, k > lastMatch, let dt = peaks[k].separation {
                rows[i].ecgTime = peaks[k].time
                rows[i].errorMS = dt - rows[i].duration
                lastMatch = k
            }
        }
        return rows
    }
}
