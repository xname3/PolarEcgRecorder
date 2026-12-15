import SwiftUI

struct PlotAnnotations {
    var estimates: [UInt64] = []
    var a: UInt64?
    var b: UInt64?
    var segments: [QualitySegment] = []

    func draw(in context: inout GraphicsContext, size: CGSize, start: Double, duration: Double) {
        func x(_ time: UInt64) -> CGFloat { (Double(time) - start) / duration * size.width }
        for item in segments where item.quality != .good && Double(item.range.upperBound) > start &&
            Double(item.range.lowerBound) < start + duration {
            let left = x(item.range.lowerBound)
            let rect = CGRect(x: left, y: size.height - 4, width: x(item.range.upperBound) - left, height: 4)
            context.fill(Path(rect), with: .color(item.quality.tint.opacity(0.7)))
        }
        func marker(_ time: UInt64, _ color: Color, _ title: String?) {
            let position = x(time)
            guard position >= 0, position < size.width else { return }
            var line = Path()
            line.move(to: CGPoint(x: position, y: title == nil ? size.height * 0.5 : 0))
            line.addLine(to: CGPoint(x: position, y: size.height))
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: title == nil ? [2, 2] : []))
            if let title {
                context.draw(Text(title).font(.caption.bold()).foregroundStyle(color),
                             at: CGPoint(x: max(7, min(position + 7, size.width - 7)), y: 10))
            } else {
                let dot = CGRect(x: position - 3, y: size.height - 11, width: 6, height: 6)
                context.fill(Path(ellipseIn: dot), with: .color(color))
            }
        }
        for time in estimates { marker(time, .blue, nil) }
        if let a { marker(a, .teal, "A") }
        if let b { marker(b, .purple, "B") }
    }
}

struct QualityBadge: View {
    @Environment(\.appLocalization) private var l
    let quality: SignalQuality
    var body: some View {
        Label {
            Text(quality.label(l))
        } icon: {
            Image(systemName: quality == .low ? "exclamationmark.triangle.fill" : "circle.fill")
                .foregroundStyle(quality.tint)
        }
        .font(.caption.weight(.medium))
    }
}

/// A compact voltage envelope and quality strip. The main canvas still
/// draws the individual samples at their original timestamps.
struct RecordingOverview: View {
    @Environment(\.appLocalization) private var l
    let segments: [QualitySegment]
    let events: [UInt64]
    let viewport: ECGRecordingViewport
    let offset: Double
    let move: (Double) -> Void

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in
                let scale = size.width / max(0.001, viewport.duration)
                func x(_ t: UInt64) -> Double { (Double(t) - Double(viewport.origin)) * scale / 1000 }
                func y(_ v: Int32) -> Double { 19 - max(-1, min(1, Double(v) / 2000)) * 17 }
                for item in segments {
                    let left = x(item.range.lowerBound)
                    let w = max(0.5, x(item.range.upperBound) - left)
                    if let lo = item.minimum, let hi = item.maximum {
                        let rect = CGRect(x: left, y: y(hi), width: w, height: max(1, y(lo) - y(hi)))
                        context.fill(Path(rect), with: .color(.secondary.opacity(0.45)))
                    }
                    context.fill(Path(CGRect(x: left, y: 39, width: w, height: 5)), with: .color(item.quality.tint))
                }
                let rect = CGRect(x: offset * scale, y: 1, width: min(size.width, Double(viewport.window.rawValue) * scale), height: 43)
                context.fill(Path(rect), with: .color(.teal.opacity(0.12)))
                context.stroke(Path(rect), with: .color(.teal), lineWidth: 1.5)
                for mark in events {
                    context.fill(Path(CGRect(x: x(mark), y: 0, width: 2, height: 44)), with: .color(.orange))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged {
                move(viewport.clamped($0.location.x / max(1, proxy.size.width) * viewport.duration - Double(viewport.window.rawValue) / 2))
            })
        }
        .frame(height: 45).clipped()
        .accessibilityElement()
        .accessibilityLabel(l.text("Signal overview"))
        .accessibilityAdjustableAction {
            move(viewport.clamped(offset + ($0 == .increment ? 1 : -1)))
        }
    }
}

struct CaliperControls: View {
    @Environment(\.appLocalization) private var l
    @Binding var calipers: ECGCalipers
    let samples: [ECGSample]
    let show: (UInt64) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker(l.text("Cursor"), selection: $calipers.selectingB) {
                    Text("A").tag(false)
                    Text("B").tag(true)
                }.pickerStyle(.segmented).frame(maxWidth: 130)
                Spacer()
                Button { calipers = ECGCalipers(snap: calipers.snap) } label: {
                    Image(systemName: "arrow.counterclockwise")
                }.accessibilityLabel(l.text("Reset measurement"))
                Stepper(l.text("Step by one sample"), onIncrement: { step(1) }, onDecrement: { step(-1) })
                    .labelsHidden()
                    .disabled(calipers.point(calipers.selectingB, in: samples) == nil)
            }
            Toggle(l.text("Snap to nearby peak"), isOn: $calipers.snap)
            Text(l.text("Tap A and B on the trace. Voltages are always RAW.")).font(.caption)
            ForEach([false, true], id: \.self) { b in
                if let point = calipers.point(b, in: samples) {
                    Button {
                        calipers.selectingB = b
                        show(point.time)
                    } label: {
                        Text((b ? "B   " : "A   ") + clock(point.time) + "   " +
                             String(format: "%+.3f mV", locale: l.locale, Double(point.microVolts) / 1000))
                            .font(.caption.monospacedDigit()).foregroundStyle(b ? Color.purple : .teal)
                    }
                }
            }
            if let measurement = calipers.measurement(in: samples) {
                Text(measurement.label(l)).font(.subheadline.monospacedDigit().bold())
            }
        }.buttonStyle(.borderless)
    }

    private func step(_ delta: Int) {
        calipers.step(delta, samples: samples)
        if let point = calipers.point(calipers.selectingB, in: samples) { show(point.time) }
    }
}

private func clock(_ time: UInt64) -> String {
    let date = Date(timeIntervalSince1970: Double(time) / 1000)
    return date.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3)))
}

struct IntervalReviewSection: View {
    @Environment(\.appLocalization) private var l
    let intervals: [ECGReview.Interval]
    let events: [UInt64]
    let open: (ECGReview.Interval) -> Void

    private func title(_ kind: ECGReview.Interval.Kind) -> String {
        switch kind {
        case .long: l.text("Long interval")
        case .short: l.text("Short interval")
        case .shortLong: l.text("Short then long")
        case .mismatch: l.text("ECG and RR differ")
        }
    }

    var body: some View {
        Section {
            if intervals.isEmpty { Text(l.text("No intervals selected for review.")) }
            ForEach(intervals) { item in
                Button { open(item) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title(item.kind) + " · \(item.duration) ms").bold()
                        Text(clock(item.start) + " – " + clock(item.end))
                        Text(l.text("Local median") + " \(item.typical) ms · RR " +
                             (item.sensor.map { "\($0) ms" } ?? "—"))
                        if let mark = events.first(where: { $0 >= item.start && $0 - item.start <= 30_000 }) {
                            Text(l.text("Before press") + String(format: " %.1f s", locale: l.locale, Double(mark - item.start) / 1000))
                        }
                    }.font(.subheadline.monospacedDigit())
                }
            }
        } header: {
            Text(l.text("Intervals to review · experimental"))
        } footer: {
            Text(l.text("Check the original trace. This tool can miss or misidentify peaks. It does not diagnose rhythm."))
        }
    }
}
