import Foundation
import UIKit

nonisolated enum PDFReportGenerator {
    static func write(document: ReportDocument, to url: URL,
                      attachment: (Int, ReportSignal, ECGReview) throws -> Void) throws {
        let renderer = UIGraphicsPDFRenderer(bounds: ReportPage.bounds)
        var failure: Error?
        try renderer.writePDF(to: url) { context in
            let page = ReportPage(context: context, document: document)
            let reader = ReportSignalReader(catalog: document.request.catalog)
            page.summary()
            do {
                for (index, section) in document.sections.enumerated() {
                    try Task.checkCancellation()
                    let signal = reader.read(section, includeVitals: true,
                                             stabilize: document.request.trace != .original)
                    if let measure = section.measurement {
                        for point in [measure.a, measure.b] {
                            guard signal.ecg.contains(where: { !$0.isCorrupt && $0.timestamp == point.time && $0.microVolts == point.microVolts })
                            else { throw DataIntegrityError.noData }
                        }
                    }
                    let review = ECGReview(ecg: signal.ecg, hr: signal.hr, rr: signal.rr,
                                           range: section.range, experimental: document.request.analysis)
                    try attachment(index, signal, review)
                    let mode = document.request.trace
                    let primary = PrintableTrace(signal, raw: mode != .stabilized)
                    let secondary = mode == .both ? PrintableTrace(signal, raw: false) : nil
                    page.highlights(index: index, section: section, signal: signal, review: review,
                                    primary: primary, secondary: secondary)
                    page.waveform(index: index, section: section, signal: signal, trace: primary)
                    if let secondary {
                        page.waveform(index: index, section: section, signal: signal, trace: secondary)
                    }
                }
            } catch { failure = error }
        }
        if let failure { throw failure }
    }
}

/// Share the same masked values between the full-scale overview and strips.
nonisolated private struct PrintableTrace {
    let raw: Bool
    let values: [Double?]
    let peak: Double

    init(_ signal: ReportSignal, raw: Bool) {
        self.raw = raw
        values = signal.ecg.enumerated().map { index, sample in
            guard !sample.isCorrupt else { return nil }
            return raw ? Double(sample.microVolts) : signal.stabilized?[index]
        }
        peak = values.reduce(0.0) { max($0, abs($1 ?? 0)) }
    }
}

/// Calibrated strips use a fixed physical grid. Overviews are explicitly uncalibrated.
nonisolated private final class ReportPage {
    private static let mm: CGFloat = 72 / 25.4
    static let bounds = CGRect(x: 0, y: 0, width: 297 * mm, height: 210 * mm)
    private let margin = 23.5 * mm
    private let bottom = 195 * mm
    private let width = 250 * mm
    private let context: UIGraphicsPDFRendererContext
    private let document: ReportDocument
    private let localization: AppLocalization
    private let formatter = DateFormatter()
    private var segmentQuality: [QualitySegment] = []
    private var estimates: [UInt64] = []
    private var measurement: ECGMeasurement?
    private var page = 0
    private var cursor: CGFloat = 0
    private var title = ""
    private let ink = UIColor(red: 0.06, green: 0.15, blue: 0.21, alpha: 1)
    private let teal = UIColor(red: 0, green: 0.32, blue: 0.35, alpha: 1)
    private let orange = UIColor(red: 0.79, green: 0.22, blue: 0.05, alpha: 1)

    init(context: UIGraphicsPDFRendererContext, document: ReportDocument) {
        self.context = context
        self.document = document
        localization = document.request.localization
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS Z"
    }

    private func time(_ ms: UInt64) -> String {
        formatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    private func label(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat,
                       color: UIColor, bold: Bool = false) {
        (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
            .font: UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular),
            .foregroundColor: color
        ])
    }

    private func begin(_ name: String) {
        context.beginPage()
        context.cgContext.setFillColor(UIColor.white.cgColor)
        context.cgContext.fill(Self.bounds)
        page += 1
        title = name
        label(title, x: margin, y: 9 * Self.mm, size: 15, color: ink, bold: true)
        label("POLAR H10   /   130 Hz", x: 237 * Self.mm, y: 10 * Self.mm, size: 9, color: teal, bold: true)
        let cg = context.cgContext
        cg.setFillColor(teal.cgColor)
        cg.fill(CGRect(x: margin, y: 17 * Self.mm, width: width, height: 1))
        let footer = localization.text("Polar H10 ECG recording · Page \(page)")
        label(footer, x: margin, y: 198 * Self.mm, size: 8, color: ink)
        label("A4    ·    100%", x: 249 * Self.mm, y: 198 * Self.mm,
              size: 8, color: ink, bold: true)
        cursor = 20 * Self.mm
    }

    private func paragraph(_ value: String, emphasis: Bool = false, warning: Bool = false) {
        let font = UIFont.systemFont(ofSize: emphasis ? 11 : 10, weight: emphasis ? .semibold : .regular)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: warning ? orange : (emphasis ? teal : ink)
        ]
        let size = CGSize(width: width, height: .greatestFiniteMagnitude)
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let height = ceil((value as NSString).boundingRect(with: size, options: options,
                                                          attributes: attributes, context: nil).height) + 2
        if height > bottom - 20 * Self.mm, value.count > 1 {
            let split = value.index(value.startIndex, offsetBy: value.count / 2)
            paragraph(String(value[..<split]), emphasis: emphasis, warning: warning)
            paragraph(String(value[split...]), emphasis: emphasis, warning: warning)
            return
        }
        if cursor + height > bottom { begin(title) }
        (value as NSString).draw(with: CGRect(x: margin, y: cursor, width: width, height: height),
                                 options: options, attributes: attributes, context: nil)
        cursor += height + 2
    }

    func summary() {
        let request = document.request
        begin(localization.text("ECG RECORDING REPORT"))
        paragraph(localization.text("Polar H10 · 130 Hz · single channel · timestamps in local time with UTC offset"), emphasis: true)
        paragraph(localization.text("This report contains recorded ECG and manual event markers. No automated rhythm or morphology diagnosis is performed."))
        paragraph(localization.text("Print at actual size on A4 paper. Each small square is 1 mm. Calibration pulse 1 mV for 200 ms."))
        paragraph(localization.text("Missing and flagged samples appear as gaps. Orange markers indicate button presses."))
        paragraph(localization.text("ECG strips · 25 mm/s · 10 mm/mV. Overviews use a separate scale. Quality is estimated."))
        if document.numbers.keys.contains(where: { request.notes[$0]?.estimatedTime(for: $0) != nil }) {
            paragraph(localization.text("Blue marks show estimated symptom times."))
        }
        if request.trace != .stabilized {
            paragraph(localization.text("RAW · Original sensor voltages without software filtering."))
        }
        if request.trace != .original {
            paragraph(localization.text("Stabilized ECG uses a bidirectional 0.67 Hz filter. Check edges and gaps against RAW. Runs shorter than 130 samples are unfiltered."))
        }
        if request.edf {
            paragraph(localization.text("EDF+ contains placeholders. Exclude samples with status 0 or 2 from analysis."), warning: true)
        }
        if request.ishne {
            paragraph(localization.text("ISHNE uses nominal 130 Hz and whole seconds. Use CSV for exact sample and event times."))
        }
        for field in request.profile.keys.sorted() {
            if let value = request.profile[field], !value.isEmpty { paragraph(field + " — " + value) }
        }
        for (index, recording) in document.summaries.enumerated() {
            cursor += 4
            paragraph(localization.text("Continuous ECG") + "   #" + String(index + 1), emphasis: true)
            if let range = recording.extent {
                let seconds = Double(range.upperBound - range.lowerBound) / 1000
                let duration = String(format: localization.text("Duration: %.1f s"), locale: .current, seconds)
                paragraph(time(range.lowerBound) + "   –   " + time(range.upperBound) + "   ·   " + duration)
            }
            if recording.hasGaps {
                paragraph(localization.text("Timing gaps or flagged samples are present. Blank portions in ECG strips are not reconstructed."), warning: true)
            }
            if recording.excerpts.isEmpty {
                paragraph(localization.text("Heart rate excerpts unavailable. A full minute with continuous ECG and sensor heart rate is required."), warning: true)
            }
        }
        if document.numbers.isEmpty {
            paragraph(localization.text("No manual events were marked."))
        } else {
            cursor += 6
            paragraph(localization.text("Each event covers 30 seconds before and 15 seconds after the button press. Overlapping events share one trace."), emphasis: true)
            for mark in document.numbers.keys.sorted() {
                let number = document.numbers[mark] ?? 0
                let event = localization.text("MANUAL EVENT \(number) / \(document.numbers.count)")
                paragraph(event + "    ·    " + time(mark), emphasis: true)
                if let note = request.notes[mark] {
                    paragraph(note.description(localization))
                    if let estimate = note.estimatedTime(for: mark) {
                        paragraph(localization.text("Estimated symptom time") + " · " + time(estimate))
                    }
                }
            }
        }
    }

    func waveform(index: Int, section: ReportSection, signal: ReportSignal, trace: PrintableTrace) {
        let basic = section.marks.isEmpty && section.measurement != nil ? localization.text("Measurement ECG") : localization.text("Event ECG")
        let name = section.excerpts.isEmpty ? basic :
            section.excerpts.map { $0.slowest ? localization.text("SLOWEST HR") : localization.text("FASTEST HR") }
                .joined(separator: " / ")
        let mode = trace.raw ? "RAW" : localization.text("Stabilized") + " · 0.67 Hz"
        begin(String(format: "ECG-%03d", index + 1) + "   ·   " + name + "   ·   " + mode)
        if signal.incomplete(in: section.range) {
            paragraph(localization.text("Incomplete ECG coverage. Missing or flagged samples are left blank."), warning: true)
        }
        for excerpt in section.excerpts {
            let key = excerpt.slowest ? localization.text("Slowest") : localization.text("Fastest")
            let seconds = (excerpt.average.upperBound - excerpt.average.lowerBound) / 1000
            let average = String(format: "%.1f bpm", locale: localization.locale, excerpt.bpm)
            paragraph("\(key)   ·   \(average)   ·   \(seconds) s   ·   \(time(excerpt.average.lowerBound)) – \(time(excerpt.average.upperBound))", emphasis: true)
        }
        if !section.excerpts.isEmpty,
           let index = document.summaries.firstIndex(where: { section.roots.contains($0.root) }) {
            paragraph(localization.text("Continuous ECG") + "   #" + String(index + 1))
        }
        var start = section.range.lowerBound
        while start < section.range.upperBound {
            let end = start + min(10_000, section.range.upperBound - start)
            let indices = ECGWindow.indices(in: signal.ecg, from: start, to: end)
            row(start: start, end: end, samples: signal.ecg, values: trace.values,
                indices: indices,
                marks: section.marks.filter { $0 >= start && $0 < end })
            start = end
        }
    }

    private func row(start: UInt64, end: UInt64, samples: [ECGSample], values: [Double?],
                     indices: Range<Int>, marks: [UInt64], speed: CGFloat = 25) {
        let peak = indices.reduce(0.0) { max($0, abs(values[$1] ?? 0)) }
        let height = 26 * Self.mm
        if cursor + height + 6 * Self.mm > bottom { begin(title) }
        let seconds = String(format: "%g s", locale: localization.locale, Double(end - start) / 1000)
        label(time(start) + "    ·    " + seconds, x: margin, y: cursor, size: 9, color: ink)
        if peak > 1300 {
            label(localization.text("Outside ±1.3 mV · see overview"),
                  x: margin + 80 * Self.mm, y: cursor, size: 9, color: orange, bold: true)
        }
        let scale = "\(Int(speed)) mm/s · 10 mm/mV"
        label(scale, x: 241 * Self.mm, y: cursor, size: 8, color: teal)
        let rect = CGRect(x: margin, y: cursor + 5 * Self.mm,
                          width: CGFloat(end - start) * speed / 1000 * Self.mm, height: height)
        label(String(format: "%.2f mV", locale: Locale.current, 1.0), x: 5 * Self.mm, y: cursor, size: 7, color: teal)
        grid(rect, speed: speed)
        let cg = context.cgContext
        func x(_ timestamp: UInt64) -> CGFloat { rect.minX + CGFloat(timestamp - start) * speed / 1000 * Self.mm }
        cg.saveGState()
        cg.clip(to: rect)
        annotations(rect: rect, start: start, end: end, x: x)
        // Keep the event marker behind the measured voltage, even when a
        // press lies exactly on a peak or on the first column of a row.
        cg.setStrokeColor(orange.cgColor)
        cg.setLineWidth(1.2)
        cg.setLineDash(phase: 0, lengths: [4, 2])
        for mark in marks {
            let position = x(mark)
            cg.move(to: CGPoint(x: position, y: rect.minY))
            cg.addLine(to: CGPoint(x: position, y: rect.maxY))
            cg.strokePath()
        }
        cg.setLineDash(phase: 0, lengths: [])
        cg.setLineWidth(0.68)
        cg.setStrokeColor(ink.cgColor)
        cg.setLineJoin(.round)
        var previous: UInt64?
        var clipped: [CGPoint] = []
        var side = 0
        for i in indices {
            guard let value = values[i] else { previous = nil; continue }
            let t = samples[i].timestamp
            let point = CGPoint(x: x(t), y: rect.midY - value * 0.01 * Self.mm)
            let nextSide = value > 1300 ? 1 : (value < -1300 ? -1 : 0)
            if nextSide != 0 && nextSide != side {
                clipped.append(CGPoint(x: point.x, y: nextSide > 0 ? rect.minY : rect.maxY))
            }
            side = nextSide
            if let previous, ECGPlotGeometry.contiguous(previous, t) { cg.addLine(to: point) }
            else { cg.move(to: point) }
            previous = t
        }
        cg.strokePath()
        cg.restoreGState()
        cg.setFillColor(orange.cgColor)
        for point in clipped {
            cg.fillEllipse(in: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4))
        }
        for mark in marks {
            let position = x(mark)
            cg.move(to: CGPoint(x: position - 4, y: rect.minY - 3))
            cg.addLine(to: CGPoint(x: position + 4, y: rect.minY - 3))
            cg.addLine(to: CGPoint(x: position, y: rect.minY + 1))
            cg.fillPath()
        }
        if !marks.isEmpty {
            let labels = marks.map { "#\(document.numbers[$0] ?? 0)" }.joined(separator: " ")
                + (marks.count == 1 ? "  ·  " + time(marks[0]) : "")
            let text = labels as NSString
            text.draw(in: CGRect(x: 170 * Self.mm, y: cursor, width: 70 * Self.mm, height: 12),
                      withAttributes: [.font: UIFont.boldSystemFont(ofSize: 8), .foregroundColor: orange])
        }
        cursor = rect.maxY + Self.mm
    }

    private func grid(_ rect: CGRect, speed: CGFloat) {
        let cg = context.cgContext
        let mm = Self.mm
        for major in [false, true] {
            cg.setStrokeColor(UIColor(red: 0.80, green: 0.38, blue: 0.36, alpha: major ? 0.47 : 0.22).cgColor)
            cg.setLineWidth(major ? 0.36 : 0.18)
            for i in 0...Int(rect.width / mm) where i.isMultiple(of: 5) == major {
                let x = rect.minX + CGFloat(i) * mm
                cg.move(to: CGPoint(x: x, y: rect.minY))
                cg.addLine(to: CGPoint(x: x, y: rect.maxY))
            }
            let half = Int((rect.height / (2 * mm)).rounded(.down))
            for i in -half...half where i.isMultiple(of: 5) == major {
                let y = rect.midY + CGFloat(i) * mm
                cg.move(to: CGPoint(x: rect.minX, y: y))
                cg.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            cg.strokePath()
        }
        cg.stroke(rect)
        cg.setStrokeColor(ink.cgColor)
        cg.setLineWidth(0.75)
        let onset = -4 - speed / 5
        cg.move(to: CGPoint(x: rect.minX + (onset - 2) * mm, y: rect.midY))
        for (x, y): (CGFloat, CGFloat) in [(onset, 0), (onset, 10), (-4, 10), (-4, 0), (-2, 0)] {
            cg.addLine(to: CGPoint(x: rect.minX + x * mm, y: rect.midY - y * mm))
        }
        cg.strokePath()
    }
}

nonisolated private extension ReportPage {
    var blue: UIColor { UIColor(red: 0.06, green: 0.33, blue: 0.75, alpha: 1) }

    func annotations(rect: CGRect, start: UInt64, end: UInt64, x: (UInt64) -> CGFloat) {
        let cg = context.cgContext
        for part in segmentQuality where part.quality != .good && part.range.overlaps(start..<end) {
            let left = x(max(start, part.range.lowerBound))
            let color: UIColor = switch part.quality {
            case .low: .systemRed
            case .reduced: .systemOrange
            default: .gray
            }
            cg.setFillColor(color.cgColor)
            cg.fill(CGRect(x: left, y: rect.maxY - 2, width: x(min(end, part.range.upperBound)) - left, height: 2))
        }
        for time in estimates where (start..<end).contains(time) {
            // A zero-second estimate shares its x coordinate with the press.
            cg.setFillColor(blue.cgColor)
            cg.fillEllipse(in: CGRect(x: x(time) - 3, y: rect.maxY - 7, width: 6, height: 6))
            cg.setStrokeColor(blue.cgColor)
            cg.setLineWidth(1.3)
            cg.setLineDash(phase: 0, lengths: [2, 2])
            cg.move(to: CGPoint(x: x(time), y: rect.midY))
            cg.addLine(to: CGPoint(x: x(time), y: rect.maxY))
            cg.strokePath()
        }
        cg.setLineDash(phase: 0, lengths: [])
        if let m = measurement {
            for (letter, point) in [("A", m.a), ("B", m.b)] where (start..<end).contains(point.time) {
                let position = x(point.time)
                cg.setStrokeColor(teal.cgColor)
                cg.setLineWidth(0.9)
                cg.move(to: CGPoint(x: position, y: rect.minY))
                cg.addLine(to: CGPoint(x: position, y: rect.maxY))
                cg.strokePath()
                label(letter, x: min(position + 2, rect.maxX - 8), y: rect.minY, size: 8, color: teal, bold: true)
            }
        }
    }

    func highlights(index: Int, section: ReportSection, signal: ReportSignal, review: ECGReview,
                    primary: PrintableTrace, secondary: PrintableTrace?) {
        let request = document.request
        segmentQuality = review.timeline.segments
        estimates = section.marks.compactMap { request.notes[$0]?.estimatedTime(for: $0) }
        measurement = section.measurement
        let events = section.excerpts.isEmpty ? section.marks : []
        guard !events.isEmpty || measurement != nil || primary.peak > 1300 ||
              (secondary?.peak ?? 0) > 1300 || request.rrGraph else { return }
        let heading = String(format: "ECG-%03d", index + 1) + "   ·   " + localization.text("Signal overview")
        if index != 0 || cursor > 148 * Self.mm { begin(heading) }
        let mode = primary.raw ? "RAW" : localization.text("Stabilized")
        paragraph(heading + "   ·   " + mode + "   ·   " + time(section.range.lowerBound), emphasis: true)
        paragraph(localization.text("Quality strip · red = low, orange = reduced, gray = unknown. Check the original trace."))
        overview(section, signal.ecg, primary)
        if let secondary, secondary.peak > 1300 {
            if cursor + 38 * Self.mm > bottom { begin(heading) }
            paragraph(heading + "   ·   " + localization.text("Stabilized"), emphasis: true)
            overview(section, signal.ecg, secondary)
        }
        if let m = measurement {
            paragraph(localization.text("My measurement") + "   ·   RAW   ·   " + m.label(localization), emphasis: true)
            paragraph("A    \(time(m.a.time))    \(m.a.microVolts) µV      /      B    \(time(m.b.time))    \(m.b.microVolts) µV")
        }
        func strip(from lower: UInt64, to upper: UInt64, speed: CGFloat) {
            let indices = ECGWindow.indices(in: signal.ecg, from: lower, to: upper)
            row(start: lower, end: upper, samples: signal.ecg, values: primary.values, indices: indices,
                marks: section.marks.filter { (lower..<upper).contains($0) }, speed: speed)
        }
        for mark in events {
            if cursor + 72 * Self.mm > bottom { begin(heading + "   ·   " + mode) }
            let start = mark - min(mark, 10_000)
            let end = mark + 5000
            let quality = review.timeline.quality(in: start..<end)
            paragraph("#\(document.numbers[mark] ?? 0)    \(time(mark))    ·    " + quality.label(localization), emphasis: true)
            strip(from: start, to: mark, speed: 25)
            strip(from: mark, to: end, speed: 25)
        }
        if request.detail || measurement != nil {
            var centers: [UInt64] = []
            if request.detail {
                centers = events.map { request.notes[$0]?.estimatedTime(for: $0) ?? $0 }
            }
            if let m = measurement {
                centers.removeAll { center in
                    let midpoint = m.a.time + m.duration / 2
                    return m.duration < 5000 && abs(Double(midpoint) - Double(center)) < 2400
                }
                if m.duration < 5000 { centers.append(m.a.time + m.duration / 2) }
                else { centers += [m.a.time, m.b.time] }
            }
            for center in Set(centers).sorted() {
                let range = section.range
                let latest = range.upperBound - min(5000, range.upperBound - range.lowerBound)
                let lower = max(range.lowerBound, min(latest, center - min(center, 2500)))
                if cursor + 41 * Self.mm > bottom { begin(heading + "   ·   " + mode) }
                paragraph(localization.text("Enlarged event strips · 50 mm/s") + "   ·   " + mode, emphasis: true)
                strip(from: lower, to: lower + min(5000, range.upperBound - lower), speed: 50)
            }
        }
        if request.rrGraph { rrChart(signal.rr) }
    }

    func overview(_ section: ReportSection, _ ecg: [ECGSample], _ trace: PrintableTrace) {
        let range = section.range
        let scale = max(1000, ceil(trace.peak / 100) * 100)
        let description = String(format: "%.1f s   ·   ±%.1f mV", locale: localization.locale,
                                 Double(range.upperBound - range.lowerBound) / 1000, scale / 1000)
        paragraph(description + "   ·   " + localization.text("Full range · overview only"))
        let rect = CGRect(x: margin, y: cursor, width: width, height: 22 * Self.mm)
        let cg = context.cgContext
        func x(_ time: UInt64) -> CGFloat {
            rect.minX + width * CGFloat(time - range.lowerBound) / CGFloat(range.upperBound - range.lowerBound)
        }
        cg.saveGState()
        cg.setStrokeColor(UIColor.lightGray.cgColor)
        cg.stroke(rect)
        cg.clip(to: rect)
        annotations(rect: rect, start: range.lowerBound, end: range.upperBound, x: x)
        cg.setStrokeColor(orange.cgColor)
        for t in section.marks {
            cg.move(to: CGPoint(x: x(t), y: rect.minY))
            cg.addLine(to: CGPoint(x: x(t), y: rect.maxY))
        }
        cg.strokePath()
        cg.setStrokeColor(ink.cgColor)
        cg.setLineWidth(0.45)
        var previous: UInt64?
        for (i, sample) in ecg.enumerated() {
            guard let v = trace.values[i] else { previous = nil; continue }
            let p = CGPoint(x: x(sample.timestamp), y: rect.midY - v / scale * rect.height * 0.49)
            if let previous, ECGPlotGeometry.contiguous(previous, sample.timestamp) { cg.addLine(to: p) }
            else { cg.move(to: p) }
            previous = sample.timestamp
        }
        cg.strokePath()
        cg.restoreGState()
        cursor = rect.maxY + 2 * Self.mm
    }

    func rrChart(_ rows: [HRVSample]) {
        if cursor + 37 * Self.mm > bottom { begin(title) }
        let items = rows.flatMap { row in row.rrIntervals.map { row.contact == .lost || $0 <= 0 ? nil : $0 } }
        guard let maximum = items.compactMap({ $0 }).max() else {
            paragraph(localization.text("No RR interval data was recorded."))
            return
        }
        paragraph(localization.text("RR in packet order · horizontal axis shows interval number, not time."), emphasis: true)
        let rect = CGRect(x: margin + 18 * Self.mm, y: cursor, width: width - 18 * Self.mm, height: 24 * Self.mm)
        let cg = context.cgContext
        label("\(maximum) ms", x: margin, y: rect.minY, size: 8, color: ink)
        label("0 ms", x: margin, y: rect.maxY - 8, size: 8, color: ink)
        cg.setStrokeColor(UIColor.lightGray.cgColor)
        cg.stroke(rect)
        cg.setFillColor(teal.cgColor)
        for (i, duration) in items.enumerated() {
            guard let duration else { continue }
            let x = rect.minX + CGFloat(i) / CGFloat(max(1, items.count - 1)) * rect.width
            let y = rect.maxY - CGFloat(duration) / CGFloat(maximum) * rect.height
            cg.fillEllipse(in: CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3))
        }
        cursor = rect.maxY + 3 * Self.mm
    }
}
