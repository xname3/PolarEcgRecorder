import SwiftUI

/// The same geometry drives drawing, inspection and clipping feedback.
struct ECGInspectionView: View {
    @Environment(\.appLocalization) private var l
    @AppStorage("ecgPaperGrid") private var paper = false
    @Binding var cursor: Double?
    let samples: [ECGPlotSample]
    let start: Double
    let window: ECGViewingWindow
    let amplitude: Double
    let raw: Bool
    let compare: Bool
    let events: [UInt64]
    let live: Bool
    var frozen = false
    var noisy = false
    var annotations = PlotAnnotations()
    var landscapeMode: ECGDisplayMode?
    var onResume: (() -> Void)?
    var onZoom: ((ECGViewingWindow) -> Void)?
    var onHold: (() -> Void)?
    let detail: (Double) -> Void
    let fit: () -> Void
    var pan: ((CGFloat, Bool) -> Void)?

    @State private var inspecting = false
    @GestureState private var magnifying = false
    @State private var panning = false
    private var duration: Double { window.milliseconds }

    private var bounds: (peak: Double, count: Int, gap: Bool) {
        var peak = 0.0
        var count = 0
        var previous: UInt64?
        var gap = false
        for sample in samples where Double(sample.timestamp) >= start && Double(sample.timestamp) < start + duration {
            guard let value = sample.voltage(showRaw: raw) else { gap = true; continue }
            if let previous, !ECGPlotGeometry.contiguous(previous, sample.timestamp) { gap = true }
            previous = sample.timestamp
            peak = max(peak, abs(value))
            if compare { peak = max(peak, abs(sample.raw ?? 0)) }
            count += 1
        }
        return (peak, count, gap)
    }

    var body: some View {
        let signal = bounds
        let grid = ECGPlotGrid(window: window, amplitude: amplitude, square: paper)
        VStack(spacing: 4) {
            GeometryReader { proxy in
                let size = grid.size(in: proxy.size)
                ECGPlotCanvas(samples: samples, start: start, grid: grid,
                              showRaw: raw, events: events, overlayRaw: compare, cursor: cursor,
                              showPoints: duration <= 2000 && size.width / (duration * 0.13) >= 2.4, annotations: annotations)
                    .frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
                    .gesture(tap(width: size.width))
                    .gesture(ECGSampleHold { x in
                        guard let x else { inspecting = false; return }
                        guard !magnifying, !panning else { return }
                        if !inspecting && live && !frozen { onHold?() }
                        inspecting = true
                        cursor = time(at: x, width: size.width)
                    })
                    .simultaneousGesture(drag(width: size.width), isEnabled: pan != nil && (!live || landscapeMode != nil))
                    .simultaneousGesture(zoom, isEnabled: onZoom != nil)
                    .onChange(of: magnifying) { _, active in
                        if active && panning { pan?(0, true); panning = false }
                    }
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
            if landscapeMode == nil {
                ECGPlotAxis(grid: grid, live: live && !frozen)
            }
            HStack(spacing: 5) {
                if let landscapeMode {
                    Text(landscapeMode.title(in: l) + " · " +
                         String(format: l.text("±%g mV"), locale: l.locale, amplitude / 1000) +
                         " · " + l.text("\(window.rawValue) s"))
                        .accessibilityIdentifier("ecg.scale")
                    Spacer(minLength: 0)
                } else if frozen {
                    Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
                        .accessibilityLabel(l.text("Preview paused"))
                }
                if let cursor, cursor >= start, cursor < start + duration {
                    readout(cursor)
                } else if signal.count == 0 {
                    Text(l.text("No drawable samples in this window."))
                } else if signal.gap {
                    Label(l.text("Signal gap"), systemImage: "waveform.slash").foregroundStyle(.orange)
                } else if noisy {
                    Label(l.text("Persistent noise · check strap"), systemImage: "waveform").foregroundStyle(.orange)
                } else if frozen && landscapeMode == nil {
                    Text(l.text("Preview paused"))
                } else if compare && !raw {
                    Text(l.text("Dashed line · original ECG"))
                } else if landscapeMode != nil {
                    let step = grid.majorMicroVolts / 1000
                    Text(String(format: l.text("Grid · 0.2 s × %g mV"), locale: l.locale, step))
                } else if !live && !raw {
                    Text(l.text("Bidirectional filter · check edges in RAW"))
                } else if signal.peak <= amplitude {
                    Text(l.text("Tap for detail · hold to inspect"))
                }
                if landscapeMode == nil { Spacer(minLength: 0) }
                if signal.peak > amplitude {
                    Button(action: fit) {
                        Label(l.text("Fit all") + " · " + String(format: "%.2f mV", locale: l.locale, signal.peak / 1000),
                              systemImage: "arrow.up.and.down").foregroundStyle(.orange)
                    }.buttonStyle(.borderless).fixedSize()
                }
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .lineLimit(1).frame(minHeight: 24)
        }
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double {
        start + min(duration - 1, duration * max(0, x) / max(1, width))
    }

    private func readout(_ time: Double) -> some View {
        let probe = ECGProbe(time: time, samples: samples, raw: raw)
        let date = Date(timeIntervalSince1970: Double(probe.timestamp) / 1000)
        let stamp = date.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3)).locale(l.locale))
        let value = probe.voltage.map { String(format: "%.3f mV", locale: l.locale, $0 / 1000) } ?? l.text("No sample")
        return Text(stamp + " · " + value).accessibilityIdentifier("ecg.readout")
    }

    private func tap(width: CGFloat) -> some Gesture {
        SpatialTapGesture(count: onResume == nil ? 1 : 2)
            .exclusively(before: SpatialTapGesture())
            .onEnded { value in
                let location: CGPoint
                switch value {
                case .first(let tap):
                    if let onResume { onResume(); return }
                    location = tap.location
                case .second(let tap):
                    location = tap.location
                }
                let time = time(at: location.x, width: width)
                cursor = time
                detail(time)
            }
    }

    private var zoom: some Gesture {
        MagnifyGesture()
            .updating($magnifying) { _, state, _ in state = true }
            .onEnded { value in
                let span = window.zoomed(by: value.magnification)
                if span != window { onZoom?(span) }
            }
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard !inspecting, !magnifying, abs(value.translation.width) > abs(value.translation.height) else { return }
                panning = true
                cursor = nil
                pan?(value.translation.width / max(1, width), false)
            }
            .onEnded { value in
                guard panning else { return }
                panning = false
                pan?(value.translation.width / max(1, width), true)
            }
    }
}

/// A stationary hold must yield its location immediately, without requiring
/// a subsequent drag or firing the single-tap zoom when the finger lifts.
private struct ECGSampleHold: UIGestureRecognizerRepresentable {
    let update: (CGFloat?) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.35
        recognizer.allowableMovement = 8
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: update(context.converter.location(in: .local).x)
        default: update(nil)
        }
    }
}
