import SwiftUI

/// The dashboard and its expanded layout share this trace. Switching layouts
/// or presentation modes must never discard already visible samples.
@Observable
final class LiveECGTrace {
    var snapshot: ECGSnapshot?
    var locked: Double?
    var compare = false
    var cursor: Double?
    var window = ECGLiveWindow()
    private(set) var marks: [UInt64] = []

    func remember(_ timestamp: UInt64) {
        guard timestamp != marks.last else { return }
        marks.removeAll { Double($0) < Double(timestamp) - ECGLiveWindow.reviewDuration - 1000 }
        marks.append(timestamp)
    }

    func resume() {
        snapshot = nil
        cursor = nil
    }

    func reset() {
        resume()
        locked = nil
        window = ECGLiveWindow()
        marks.removeAll()
    }
}

struct LiveECGGraphView: View {
    @Environment(\.appLocalization) private var language
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var manager = PolarManager.shared
    @AppStorage("livePreviewEnabled") private var livePreviewEnabled = true
    private var options = ECGPlotOptions()

    let trace: LiveECGTrace
    var wide = false
    var height: CGFloat? = nil
    var landscape = false
    @State private var dragStart: Double?
    @State private var dragAmplitude: Double?

    private var showsPreview: Bool {
        livePreviewEnabled || manager.isStreaming || manager.isEventRecording
    }

    private var keepsTrace: Bool {
        scenePhase == .active && showsPreview && (manager.isECGReady || manager.isRecovering)
    }

    var body: some View {
        Group {
            if !manager.isECGReady && !(manager.isRecovering && !trace.window.samples.isEmpty) {
                placeholder(language.text("Waiting for ECG"), detail: language.text("The curve appears when ECG samples arrive from the strap."))
            } else if showsPreview {
                plot
            } else {
                placeholder(language.text("Preview hidden"), detail: language.text("ECG is still received for the 30-second event buffer. The curve appears while recording."))
            }
        }
        .onChange(of: keepsTrace, initial: true) { _, active in
            if !active { trace.reset() }
        }
        .onChange(of: manager.lastMark) { _, mark in
            if keepsTrace, let mark { trace.remember(mark) }
        }
        .task(id: manager.isRecovering) {
            guard manager.isRecovering else { return }
            // Let the last samples scroll out at real speed. Stop rendering
            // once even the longest window is blank during an extended outage.
            do { try await Task.sleep(for: .seconds(ECGViewingWindow.long.rawValue + 1)) }
            catch { return }
            if manager.isRecovering { trace.reset() }
        }
        .onChange(of: options.mode) { _, _ in resetScale() }
        .onChange(of: options.range) { _, _ in trace.locked = nil; resetScale() }
        .onChange(of: options.window) { _, _ in resetScale() }
        .onChange(of: trace.snapshot == nil) { _, live in
            if live {
                dragStart = nil
                dragAmplitude = nil
                resetScale()
            }
        }
        .onReceive(manager.ecgDataPublisher) { points in
            guard manager.isECGReady, keepsTrace else { return }
            trace.window.append(points, at: ProcessInfo.processInfo.systemUptime,
                                showRaw: options.mode == .raw, visible: options.window)
        }
    }

    private var plot: some View {
        let snapshot = trace.snapshot
        let span = snapshot?.window ?? options.window
        // Keep the longer review buffer out of the live FIR and drawing paths.
        let samples = snapshot?.samples ?? Array(trace.window.samples.suffix(2304))
        let raw = options.mode == .raw
        let visible = options.mode.preview(samples, gentle: options.gentle)
        let marks = snapshot?.marks ?? trace.marks
        let noisy = options.interference && ECGInterference.sustained(samples, before: snapshot?.rightEdge ?? (Double(samples.last?.timestamp ?? 0) + 1))
        return TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !keepsTrace || snapshot != nil)) { _ in
            let end = trace.window.end(at: ProcessInfo.processInfo.systemUptime) ?? 0
            let start = snapshot?.start ?? (end - span.milliseconds)
            let auto = ECGPlotRange.fitting(samples, showRaw: raw, since: start, until: start + span.milliseconds)
            let reference = trace.compare && !raw
                ? ECGPlotRange.fitting(samples, showRaw: true, since: start, until: start + span.milliseconds) : 0
            let fit = max(auto, reference, ECGPlotRange.fitting(visible, showRaw: raw, since: start, until: start + span.milliseconds))
            let amplitude = options.range.amplitude ?? trace.locked ?? dragAmplitude ?? max(fit, snapshot == nil ? trace.window.automaticAmplitude : 0)
            graph(visible, events: marks, start: start, end: end, span: span, amplitude: amplitude, noisy: noisy)
        }
    }

    private func graph(_ visible: [ECGPlotSample], events marks: [UInt64], start: Double, end: Double,
                       span: ECGViewingWindow, amplitude: Double, noisy: Bool) -> some View {
        let snapshot = trace.snapshot
        let pause: () -> Void = {
            if snapshot == nil {
                freeze(end: end, center: start + span.milliseconds / 2, window: span)
            } else {
                trace.resume()
            }
        }
        let setWindow: (ECGViewingWindow) -> Void = { value in
            if trace.snapshot != nil { trace.snapshot?.zoom(to: value, around: trace.cursor) }
            else { options.window = value }
        }
        let resumeAction: () -> Void = { trace.resume() }
        @Bindable var settings = trace
        return VStack(alignment: .leading, spacing: 4) {
            if !landscape {
                ECGPlotControls(window: Binding(get: { span }, set: { setWindow($0) }),
                                range: options.$range, locked: $settings.locked, compare: $settings.compare,
                                amplitude: amplitude, wide: wide, paused: snapshot != nil, onPause: pause)
            }
            if snapshot == nil && !landscape {
                QualityBadge(quality: manager.sensorContact == false ? .low : (manager.hasFreshECG ? manager.signalQuality : .unknown))
            }
            ECGInspectionView(cursor: $settings.cursor, samples: visible, start: start, window: span,
                              amplitude: amplitude, raw: options.mode == .raw, compare: trace.compare,
                              events: marks, live: true, frozen: snapshot != nil, noisy: noisy,
                              landscapeMode: landscape ? options.mode : nil,
                              onResume: landscape ? resumeAction : nil,
                              onZoom: landscape ? setWindow : nil, onHold: pause) { time in
                if let snapshot {
                    if snapshot.window.rawValue > 2 {
                        trace.snapshot?.zoom(to: .pair, around: time)
                    }
                } else {
                    freeze(end: end, center: time, window: span.rawValue > 2 ? .pair : span)
                }
            } fit: {
                trace.locked = nil
                options.range = .automatic
                resetScale()
            } pan: { fraction, finished in
                pan(fraction, finished: finished, end: end, span: span, amplitude: amplitude)
            }
            .frame(height: height)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(language.text("Live ECG"))
            .accessibilityValue(language.text("\(span.rawValue) s") + " · " + options.mode.title(in: language))
            .accessibilityIdentifier("ecg.liveGraph")
        }
    }

    private func freeze(end: Double, center: Double, window: ECGViewingWindow) {
        trace.snapshot = ECGSnapshot(samples: trace.window.samples, marks: trace.marks,
                                     end: end, center: center, window: window)
    }

    private func pan(_ fraction: CGFloat, finished: Bool, end: Double, span: ECGViewingWindow, amplitude: Double) {
        if dragStart == nil {
            if trace.snapshot == nil {
                guard fraction > 0, let first = trace.window.samples.first,
                      Double(first.timestamp) < end else { return }
                freeze(end: end, center: end - span.milliseconds / 2, window: span)
            }
            dragStart = trace.snapshot?.start
            dragAmplitude = amplitude
        }
        guard let origin = dragStart else { return }
        let atLiveEdge = trace.snapshot?.pan(from: origin, fraction: fraction) == true
        if finished {
            dragStart = nil
            dragAmplitude = nil
            if atLiveEdge { trace.resume() }
        }
    }

    private func resetScale() {
        trace.window.updateScale(at: ProcessInfo.processInfo.systemUptime, showRaw: options.mode == .raw,
                                 visible: options.window, reset: true)
    }

    private func placeholder(_ title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform.path.ecg").font(.largeTitle).foregroundStyle(.teal.opacity(0.6))
            Text(title).font(.headline)
            Text(detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.vertical, 30)
    }
}
