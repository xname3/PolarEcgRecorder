import SwiftUI

/// Navigate using measurement time so gaps retain their original width.
struct RecordedECGView<Details: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLocalization) private var language
    let samples: [ECGSample]
    let filtered: [Double]
    let events: [UInt64]
    var isEventClip = false
    var notes: [UInt64: SymptomNote] = [:]
    var review: ECGReview?
    var experimental = false
    var editNote: ((UInt64) -> Void)?
    var displayName: String?
    var createReport: ((ECGMeasurement?) -> Void)?
    @ViewBuilder let details: () -> Details

    private var options = ECGPlotOptions()
    @State private var offset: Double = 0
    @State private var positioned = false
    @State private var window: ECGViewingWindow = .short
    @State private var range: ECGPlotRange = .two
    @State private var locked: Double?
    @State private var compare = false
    @State private var cursor: Double?
    @State private var dragFraction: CGFloat = 0
    @State private var dragAmplitude: Double?
    @State private var zoomTarget: Double?
    @State private var eventFocus: UInt64?
    @State private var currentMark: UInt64?
    @State private var measuring = false
    @State private var calipers = ECGCalipers()

    private var annotations: PlotAnnotations {
        PlotAnnotations(estimates: events.compactMap { notes[$0]?.estimatedTime(for: $0) },
                        a: measuring ? calipers.point(false, in: samples)?.time : nil,
                        b: measuring ? calipers.point(true, in: samples)?.time : nil,
                        segments: review?.timeline.segments ?? [])
    }

    private var position: Double {
        viewport.clamped(offset - dragFraction * Double(window.rawValue))
    }

    private var viewport: ECGRecordingViewport {
        ECGRecordingViewport(samples: samples, events: events, window: window, isEventClip: isEventClip)
    }

    private func eventTime(_ timestamp: UInt64) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: Date(timeIntervalSince1970: Double(timestamp) / 1000))
    }

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            Group {
                if landscape {
                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            Button { dismiss() } label: {
                                Image(systemName: "chevron.backward").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel(language.text("Recordings"))
                            Text(language.text("Recorded ECG")).font(.subheadline.weight(.semibold))
                            positionLabel
                        }
                        plot(landscape: true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .background(Color(.systemBackground))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("ecg.landscapeRecording")
                } else {
                    ScrollViewReader { reader in
                        List {
                            if let displayName { Text(displayName).font(.subheadline) }
                            graphSection
                            marks(reader)
                            if experimental, let review {
                                IntervalReviewSection(intervals: review.intervals, events: events) { item in
                                    let mid = item.start + (item.end - item.start) / 2
                                    measuring = true
                                    calipers = ECGCalipers()
                                    calipers.place(at: item.start, samples: samples)
                                    calipers.place(at: item.end, samples: samples)
                                    focus(mid, span: .short)
                                    reader.scrollTo("recordedECG", anchor: .top)
                                }
                            }
                            details()
                        }
                    }
                    .safeAreaInset(edge: .bottom) {
                        if let createReport {
                            Button { createReport(calipers.measurement(in: samples)) } label: {
                                Label(language.text("Create report"), systemImage: "doc.richtext").frame(maxWidth: .infinity)
                            }.buttonStyle(.borderedProminent).padding().background(.bar)
                        }
                    }
                }
            }
            .toolbar(landscape ? .hidden : .visible, for: .navigationBar)
            .persistentSystemOverlays(landscape ? .hidden : .automatic)
            .onChange(of: landscape) { _, _ in
                dragAmplitude = nil
                dragFraction = 0
            }
        }
        .onAppear {
            guard !positioned else { return }
            range = options.range
            if isEventClip, let mark = events.first {
                focusEvent(mark, span: .long)
            } else {
                window = options.window
            }
            positioned = true
        }
        .onChange(of: window) { previous, _ in
            dragAmplitude = nil
            dragFraction = 0
            if let eventFocus {
                offset = viewport.eventOffset(for: eventFocus)
                self.eventFocus = nil
            } else if let time = zoomTarget ?? cursor {
                offset = viewport.offset(for: UInt64(max(0, time)))
            } else {
                offset = viewport.keepingCenter(at: offset, from: previous)
            }
            zoomTarget = nil
        }
    }

    private func focusEvent(_ time: UInt64, span: ECGViewingWindow) {
        currentMark = time
        cursor = nil
        zoomTarget = nil
        if window != span { eventFocus = time; window = span }
        else { offset = viewport.eventOffset(for: time) }
    }

    private func focus(_ time: UInt64, span: ECGViewingWindow) {
        cursor = nil
        eventFocus = nil
        if window != span { zoomTarget = Double(time); window = span }
        else { offset = viewport.offset(for: time) }
    }

    private var reviewTools: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let mark = currentMark ?? events.first {
                    Menu {
                        Button(language.text("Around press · 15 s")) { focusEvent(mark, span: .long) }
                        Button(language.text("Full event · 45 s")) { focusEvent(mark, span: .event) }
                        Button(language.text("Go to press")) { focus(mark, span: .short) }
                        if let estimate = notes[mark]?.estimatedTime(for: mark) {
                            Button(language.text("Go to estimated symptom")) { focus(estimate, span: .short) }
                        }
                    } label: {
                        Label(language.text("Event view"), systemImage: "flag")
                    }
                }
                Spacer()
                Button { measuring.toggle(); cursor = nil } label: {
                    Label(measuring ? language.text("Finish") : language.text("Measure"), systemImage: "ruler")
                }.accessibilityIdentifier("ecg.measure")
            }.buttonStyle(.borderless)
            if measuring {
                CaliperControls(calipers: $calipers, samples: samples) { time in
                    let start = startTime(position)
                    if time < start || time >= start + UInt64(window.milliseconds) {
                        focus(time, span: window)
                    }
                }
            }
            if !measuring, let value = calipers.measurement(in: samples) {
                Text(value.label(language)).font(.caption.monospacedDigit())
            }
            if let review {
                RecordingOverview(segments: review.timeline.segments, events: events, viewport: viewport, offset: position) {
                    cursor = nil
                    offset = $0
                }
                let lower = startTime(position)
                let upper = min(viewport.end, lower + UInt64(window.milliseconds))
                QualityBadge(quality: review.timeline.quality(in: lower..<max(lower, upper)))
                Text(language.text("Signal quality is estimated. Red indicates low quality, orange reduced and gray unknown."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !annotations.estimates.isEmpty {
                    Label(language.text("Blue marks show estimated symptom times."), systemImage: "flag.fill")
                        .foregroundStyle(.blue).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var positionLabel: some View {
        HStack {
            Text(eventTime(startTime(position))).accessibilityIdentifier("ecg.startTime")
            Spacer()
            Text(String(format: language.text("%.1f / %.1f s"), locale: language.locale, position, viewport.duration))
        }.font(.caption.monospacedDigit())
    }

    private var graphSection: some View {
        Section(language.text("Recorded ECG")) {
            VStack(alignment: .leading, spacing: 10) {
                plot(landscape: false)
                positionLabel
                reviewTools
                if viewport.maximumOffset > 0 {
                    Slider(value: Binding(get: { viewport.clamped(offset) }, set: { cursor = nil; offset = $0 }),
                           in: 0...viewport.maximumOffset)
                        .accessibilityLabel(language.text("ECG recording position"))
                }
                Text(language.text("Drag to move through the recording. Pinch to change the window. Orange lines mark button presses. Missing or flagged samples leave gaps."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .id("recordedECG")
        }
    }

    private func marks(_ reader: ScrollViewProxy) -> some View {
        Section(language.text("Marked events (\(events.count))")) {
            if events.isEmpty { Text(language.text("No events marked.")).foregroundStyle(.secondary) }
            ForEach(Array(events.enumerated()), id: \.offset) { number, timestamp in
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        cursor = nil
                        focusEvent(timestamp, span: .long)
                        positioned = true
                        withAnimation { reader.scrollTo("recordedECG", anchor: .top) }
                    } label: {
                        HStack {
                            Label(language.text("Event \(number + 1)"), systemImage: "flag.fill")
                            Spacer()
                            Text(eventTime(timestamp)).font(.caption.monospacedDigit())
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityHint(language.text("Recorded ECG"))
                    if let editNote {
                        Button { editNote(timestamp) } label: {
                            Label(notes[timestamp]?.description(language) ?? language.text("Add a note"), systemImage: "square.and.pencil")
                                .font(.subheadline).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                    }
                }.buttonStyle(.borderless)
            }
        }
    }

    private func startTime(_ seconds: Double) -> UInt64 {
        viewport.origin + UInt64((seconds * 1000).rounded())
    }

    private func plot(landscape: Bool) -> some View {
        let start = startTime(position)
        let length = UInt64(window.milliseconds)
        let end = min(start, UInt64.max - length) + length
        let mode = options.mode
        let raw = mode == .raw
        let source = displaySamples(start: start, end: end)
        let points = mode.preview(source, gentle: options.gentle)
        let from = Double(start), until = Double(end)
        let reference = compare && !raw ? ECGPlotRange.fitting(source, showRaw: true, since: from, until: until) : 0
        let required = max(reference, ECGPlotRange.fitting(source, showRaw: raw, since: from, until: until),
                           ECGPlotRange.fitting(points, showRaw: raw, since: from, until: until))
        let amplitude = range.amplitude ?? locked ?? dragAmplitude ?? required
        return VStack(alignment: .leading, spacing: 4) {
            if !landscape {
                ECGPlotControls(window: $window, range: $range, locked: $locked, compare: $compare, amplitude: amplitude)
            }
            ECGInspectionView(cursor: $cursor, samples: points, start: from, window: window, amplitude: amplitude,
                              raw: raw, compare: compare, events: events, live: false, annotations: annotations,
                              landscapeMode: landscape ? mode : nil, onZoom: { window = $0 }) { time in
                if measuring {
                    cursor = nil
                    calipers.place(at: UInt64(time.rounded()), samples: samples)
                } else if window.rawValue > 2 {
                    zoomTarget = time
                    window = .pair
                }
            } fit: {
                locked = nil
                dragAmplitude = nil
                range = .automatic
            } pan: { fraction, finished in
                if finished {
                    offset = viewport.clamped(offset - fraction * Double(window.rawValue))
                    dragFraction = 0
                    dragAmplitude = nil
                } else {
                    if dragAmplitude == nil { dragAmplitude = amplitude }
                    dragFraction = fraction
                }
            }
            .frame(height: landscape ? nil : 256)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(language.text("Recorded ECG"))
            .accessibilityValue(eventTime(start) + " · " + language.text("\(window.rawValue) s"))
            .accessibilityIdentifier("ecg.recordedGraph")
        }
    }

    /// Neighbours are filter context only. Drawing and Auto always use [start,end).
    private func displaySamples(start: UInt64, end: UInt64) -> [ECGPlotSample] {
        let visible = ECGWindow.indices(in: samples, from: start, to: end)
        guard !visible.isEmpty else { return [] }
        let padding = options.mode == .smoothed ? (options.gentle ? ECGPreviewFIR.radius : 1) : 0
        let lower = max(0, visible.lowerBound - padding)
        let upper = min(samples.count, visible.upperBound + padding)
        return (lower..<upper).map { index in
            let sample = samples[index]
            return ECGPlotSample(timestamp: sample.timestamp, raw: sample.isCorrupt ? nil : Double(sample.microVolts),
                                 baselineRemoved: sample.isCorrupt || !filtered.indices.contains(index) ? nil : filtered[index])
        }
    }
}
