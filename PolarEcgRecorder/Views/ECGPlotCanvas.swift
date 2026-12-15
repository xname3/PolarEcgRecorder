import SwiftUI

/// Initial display preferences. History keeps navigation and scale local.
/// Acquisition, metrics, and report generation never read these keys.
struct ECGPlotOptions: DynamicProperty {
    @AppStorage("ecgPreviewMode") var mode: ECGDisplayMode = .baseline
    @AppStorage("ecgViewingWindow") var window: ECGViewingWindow = .short
    @AppStorage("ecgDisplayRange") var range: ECGPlotRange = .two

    @AppStorage("experimentalIntervals") var experimentalIntervals = false
    @AppStorage("ecgGentleFIR") var gentle = false
    @AppStorage("ecgInterferenceHint") var interference = false
    @AppStorage("ecgPaperGrid") var paper = false

    func signalPicker(_ language: AppLocalization) -> some View {
        Picker(language.text("Display signal"), selection: $mode) {
            ForEach(ECGDisplayMode.allCases, id: \.self) { mode in
                Text(mode.title(in: language)).tag(mode)
            }
        }
        .accessibilityIdentifier("ecg.signalMode")
    }

    func durationPicker(_ language: AppLocalization, selection: Binding<ECGViewingWindow>? = nil) -> some View {
        Picker(language.text("Viewing window"), selection: selection ?? $window) {
            ForEach(ECGViewingWindow.allCases.filter { $0 != .event || selection?.wrappedValue == .event }, id: \.self) { span in
                Text(language.text("\(span.rawValue) s")).tag(span)
            }
        }
        .accessibilityIdentifier("ecg.duration")
    }

    func scalePicker(_ language: AppLocalization, selection: Binding<ECGPlotRange>? = nil) -> some View {
        Picker(language.text("Amplitude"), selection: selection ?? $range) {
            ForEach(ECGPlotRange.allCases, id: \.self) { range in
                Text(range.label).tag(range)
            }
        }
    }
}

struct ECGDisplaySettingsSection: View {
    @Environment(\.appLocalization) private var language
    private var options = ECGPlotOptions()

    var body: some View {
        Section {
            options.signalPicker(language)
            options.durationPicker(language)
            options.scalePicker(language)
            Toggle(language.text("Square ECG grid"), isOn: options.$paper)
            Toggle(language.text("Gentler smoothing · experimental"), isOn: options.$gentle)
            Toggle(language.text("Persistent noise hint · experimental"), isOn: options.$interference)
            Toggle(language.text("Intervals to review · experimental"), isOn: options.$experimentalIntervals)
            Text(language.text("Saved recordings only. No alerts or rhythm diagnosis.")).font(.caption).foregroundStyle(.secondary)
        } header: {
            Text(language.text("ECG display"))
        } footer: {
            Text(language.text("Tap a trace for detail. Hold to read a sample. Filters affect the preview only. Smoothing may change peaks. The noise hint cannot assess every disturbance."))
        }
    }
}

/// Portrait controls set the signal and scale used in full-screen landscape.
struct ECGPlotControls: View {
    @Environment(\.appLocalization) private var language
    @Environment(\.dynamicTypeSize) private var typeSize
    private var options = ECGPlotOptions()
    @Binding var window: ECGViewingWindow
    @Binding var range: ECGPlotRange
    @Binding var locked: Double?
    @Binding var compare: Bool
    let amplitude: Double
    var wide = false
    var paused: Bool?
    var onPause: (() -> Void)?

    var body: some View {
        let layout = wide && !typeSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(spacing: 10))
            : AnyLayout(VStackLayout(spacing: 4))
        layout {
            options.signalPicker(language).pickerStyle(.segmented)
            HStack(spacing: 5) {
                options.durationPicker(language, selection: $window)
                    .pickerStyle(.segmented)
                    .environment(\.locale, language.locale)
                Menu {
                    options.scalePicker(language, selection: Binding(
                        get: { range }, set: { range = $0; locked = nil }
                    ))
                    if range == .automatic {
                        Button(locked == nil ? language.text("Lock scale") : language.text("Unlock scale")) {
                            locked = locked == nil ? amplitude : nil
                        }
                    }
                    Toggle(language.text("Overlay original ECG"), isOn: $compare)
                        .disabled(options.mode == .raw)
                } label: {
                    HStack(spacing: 3) {
                        if range == .automatic {
                            Image(systemName: locked == nil ? "arrow.up.and.down" : "lock.fill")
                        }
                        Text(String(format: language.text("±%g mV"), locale: language.locale, amplitude / 1000))
                            .monospacedDigit()
                        Image(systemName: "chevron.down")
                    }.font(.caption.weight(.medium)).frame(minHeight: 44)
                }
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel(language.text("Amplitude"))
                .accessibilityValue(range.label)
                .accessibilityIdentifier("ecg.displayOptions")
                if let paused, let onPause {
                    Button(action: onPause) {
                        Image(systemName: paused ? "play.fill" : "pause.fill")
                            .frame(width: 40, height: 44)
                    }.accessibilityLabel(paused ? language.text("Resume preview") : language.text("Pause preview"))
                        .accessibilityIdentifier("ecg.pause")
                }
            }
        }
    }
}

struct ECGPlotAxis: View {
    @Environment(\.appLocalization) private var language
    let grid: ECGPlotGrid
    let live: Bool

    var body: some View {
        let duration = grid.window.rawValue
        let step = grid.majorMicroVolts / 1000
        HStack(spacing: 4) {
            Text(live ? language.text("−\(duration) s") : language.text("0 s"))
            Spacer(minLength: 0)
            Text(String(format: language.text("Major grid · %g s × %g mV"), locale: language.locale,
                        ECGPlotGrid.majorMilliseconds / 1000, step))
            Spacer(minLength: 0)
            Text(live ? language.text("0 s") : language.text("\(duration) s"))
        }
        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
    }
}

/// Both axes use measured units. Duration and amplitude set the bounds. A small
/// grid cell represents a fifth of a major division when the screen allows.
struct ECGPlotCanvas: View {
    let samples: [ECGPlotSample]
    let start: Double
    let grid: ECGPlotGrid
    private var duration: Double { grid.window.milliseconds }
    private var amplitude: Double { grid.amplitude }
    let showRaw: Bool
    var events: [UInt64] = []
    var overlayRaw = false
    var cursor: Double?
    var showPoints = false
    var annotations = PlotAnnotations()

    var body: some View {
        Canvas { context, size in
            context.clip(to: Path(CGRect(origin: .zero, size: size)))
            drawGrid(in: &context, size: size)
            for event in events where Double(event) >= start && Double(event) < start + duration {
                let x = (Double(event) - start) / duration * size.width
                var marker = Path()
                marker.move(to: CGPoint(x: x, y: 0))
                marker.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(marker, with: .color(.orange), style: StrokeStyle(lineWidth: 1.8, dash: [4, 3]))
                var pointer = Path()
                pointer.move(to: CGPoint(x: x - 5, y: 0))
                pointer.addLine(to: CGPoint(x: x + 5, y: 0))
                pointer.addLine(to: CGPoint(x: x, y: 8))
                pointer.closeSubpath()
                context.fill(pointer, with: .color(.orange))
            }
            annotations.draw(in: &context, size: size, start: start, duration: duration)
            if overlayRaw && !showRaw { stroke(in: &context, size: size, raw: true, reference: true) }
            stroke(in: &context, size: size, raw: showRaw, reference: false)
            if let cursor, cursor >= start, cursor < start + duration {
                let x = (cursor - start) / duration * size.width
                var line = Path()
                line.move(to: CGPoint(x: x, y: 0))
                line.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(line, with: .color(.primary.opacity(0.65)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .background(Color(.systemBackground))
        .overlay { Rectangle().strokeBorder(.secondary.opacity(0.18), lineWidth: 0.5) }
    }

    private func stroke(in context: inout GraphicsContext, size: CGSize, raw: Bool, reference: Bool) {
        let vertices = ECGPlotGeometry.vertices(samples, start: start, duration: duration, amplitude: amplitude, showRaw: raw)
        var wave = Path()
        var dots = Path()
        var clipped = Path()
        var priorSide = 0
        for vertex in vertices {
            let x = vertex.x * size.width
            let point = CGPoint(x: x, y: vertex.y * size.height)
            if vertex.startsSegment { wave.move(to: point); priorSide = 0 } else { wave.addLine(to: point) }
            if showPoints && !reference {
                dots.addEllipse(in: CGRect(x: point.x - 1.4, y: point.y - 1.4, width: 2.8, height: 2.8))
            }
            let side = vertex.y < 0 ? 1 : (vertex.y > 1 ? -1 : 0)
            if side != 0 && side != priorSide {
                let edge: CGFloat = side == 1 ? 0 : size.height
                clipped.move(to: CGPoint(x: x, y: edge))
                clipped.addLine(to: CGPoint(x: x - 4, y: edge + CGFloat(side) * 7))
                clipped.addLine(to: CGPoint(x: x + 4, y: edge + CGFloat(side) * 7))
                clipped.closeSubpath()
            }
            priorSide = side
        }
        let style = StrokeStyle(lineWidth: reference ? 1 : (duration >= 10_000 ? 1 : 1.25),
                                lineJoin: .round, dash: reference ? [4, 3] : [])
        context.stroke(wave, with: .color(reference ? .secondary : .recorderTint), style: style)
        context.fill(dots, with: .color(.recorderTint))
        context.fill(clipped, with: .color(.orange))
    }

    private func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        var minor = Path()
        var major = Path()
        var reference = Path()
        func line(from start: CGPoint, to end: CGPoint, in path: inout Path) {
            path.move(to: start)
            path.addLine(to: end)
        }
        // 40 ms subdivisions, stronger 200 ms divisions, strongest every second.
        let minorMilliseconds = ECGPlotGrid.majorMilliseconds / 5
        let dx = size.width * minorMilliseconds / duration
        for index in 0...Int(duration / minorMilliseconds) {
            let x = Double(index) * dx
            let a = CGPoint(x: x, y: 0)
            let b = CGPoint(x: x, y: size.height)
            if index.isMultiple(of: 25) { line(from: a, to: b, in: &reference) }
            else if index.isMultiple(of: 5) { line(from: a, to: b, in: &major) }
            else if dx >= 1.8 { line(from: a, to: b, in: &minor) }
        }
        let minorHeight = size.height * grid.majorMicroVolts / (10 * amplitude)
        let subdivisions = minorHeight >= 1.8 ? 5 : 1
        let step = grid.majorMicroVolts / Double(subdivisions)
        let divisions = Int(amplitude / step)
        let dy = size.height * step / (2 * amplitude)
        for index in -divisions...divisions {
            let y = size.height * 0.5 - Double(index) * dy
            let a = CGPoint(x: 0, y: y)
            let b = CGPoint(x: size.width, y: y)
            if index == 0 { line(from: a, to: b, in: &reference) }
            else if index.isMultiple(of: subdivisions) { line(from: a, to: b, in: &major) }
            else { line(from: a, to: b, in: &minor) }
        }
        context.stroke(minor, with: .color(.secondary.opacity(0.12)), lineWidth: 0.5)
        context.stroke(major, with: .color(.secondary.opacity(0.28)), lineWidth: 0.6)
        context.stroke(reference, with: .color(.secondary.opacity(0.48)), lineWidth: 0.75)
    }
}
