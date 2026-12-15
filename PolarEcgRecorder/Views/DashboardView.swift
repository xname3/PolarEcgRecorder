import SwiftUI

struct DashboardView: View {
    @Environment(\.appLocalization) private var language
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var manager = PolarManager.shared
    @AppStorage("livePreviewEnabled") private var livePreviewEnabled = true
    @State private var showMeasurementHelp = false
    @State private var expanded: Bool
    @State private var trace = LiveECGTrace()
    @State private var recordingMinutes: Int?

    init(expanded: Bool = false) {
        self.expanded = expanded
    }

    private var monitoring: Bool { manager.isConnected || manager.isStreaming || manager.isRecovering }
    private var status: String {
        if manager.isDisconnecting { return language.text("Disconnecting from H10") }
        if manager.bluetoothAvailable == false && !manager.connectionStatus.isEmpty {
            return manager.connectionStatus.text(using: language)
        }
        if manager.isRecovering { return language.text("Reconnecting · ECG gap") }
        if manager.isConnecting || (manager.isConnected && !manager.hasFreshECG) {
            if !manager.connectionStatus.isEmpty && !manager.isECGReady {
                return manager.connectionStatus.text(using: language)
            }
            return manager.isConnected ? language.text("Waiting for ECG") : language.text("Connecting to H10")
        }
        if !manager.isConnected { return language.text("Connect your chest strap") }
        if manager.isStreaming { return language.text("Recording ECG") }
        if manager.isEventRecording { return language.text("Capturing an event") }
        return language.text("Ready for events")
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let landscape = geometry.size.width > geometry.size.height && monitoring
                    && (livePreviewEnabled || manager.isStreaming || manager.isEventRecording)
                Group {
                    if landscape {
                        LandscapeMonitor(trace: trace)
                            .preference(key: LandscapeLiveKey.self, value: manager.hasFreshECG && !showMeasurementHelp && !manager.isSelectingSensor)
                    } else if expanded && monitoring {
                        focusedGraph(wide: geometry.size.width > 580)
                    } else {
                        dashboard(size: geometry.size)
                    }
                }
                .toolbar(landscape || (expanded && monitoring) ? .hidden : .visible, for: .navigationBar)
                .persistentSystemOverlays(landscape ? .hidden : .automatic)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(language.text("ECG Recorder"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(colorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    NavigationLink(destination: HistoryView()) { Image(systemName: "clock.arrow.circlepath") }
                        .accessibilityLabel(language.text("Recording history"))
                    NavigationLink(destination: SettingsView()) { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel(language.text("Settings"))
                }
            }
            .sheet(isPresented: $showMeasurementHelp) { MeasurementHelpView() }
            .sheet(isPresented: Binding(get: { manager.isSelectingSensor }, set: { if !$0 { manager.cancelSensorSelection() } })) {
                SensorPickerView(manager: manager)
            }
            .onChange(of: monitoring) { _, active in
                if !active {
                    expanded = false
                    trace.reset()
                }
            }
            .tint(.recorderTint)
        }
    }

    private func dashboard(size: CGSize) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                if let error = manager.recordingError {
                    Label(error.text(using: language), systemImage: "exclamationmark.circle")
                        .font(.subheadline).foregroundStyle(.red).recorderCard()
                        .accessibilityIdentifier("recorder.error")
                }
                if monitoring {
                    sensorHeader
                    if manager.isRecovering { recoveryDetails }
                    if manager.sensorContact == false {
                        Label(language.text("The sensor reports no skin contact. Adjust the strap."), systemImage: "exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(.orange)
                    }
                    VStack(spacing: 8) {
                        HStack {
                            Label(language.text("Live ECG"), systemImage: "waveform.path.ecg").font(.headline)
                            Spacer()
                            Button { expanded = true } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel(language.text("Full screen"))
                            .accessibilityIdentifier("ecg.expand")
                        }
                        LiveECGGraphView(trace: trace, wide: size.width > 640,
                                         height: min(440, max(215, size.height * 0.39)))
                    }
                    .padding(.horizontal, 12).padding(.bottom, 12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                    RecordingControls(minutes: $recordingMinutes)
                    measurements
                    Button(manager.isEventRecording || manager.isStreaming
                           ? language.text("Disconnect and finish recording") : language.text("Disconnect sensor"),
                           role: .destructive) { manager.disconnect() }
                        .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityIdentifier("recorder.disconnect")
                } else {
                    connectionCard
                    introduction
                }
                Button { showMeasurementHelp = true } label: {
                    Label(language.text("How to read these measurements"), systemImage: "info.circle")
                        .font(.subheadline).frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: 850).frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { EventControl() }
    }

    /// Keep the mark action in the graph's hierarchy so rotating the device or
    /// presenting a note never creates a second recording controller.
    private func focusedGraph(wide: Bool) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Button { expanded = false } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left").frame(width: 44, height: 44)
                }
                .accessibilityLabel(language.text("Close full screen"))
                .accessibilityIdentifier("ecg.collapse")
                Text(status).font(.subheadline.weight(.medium))
                    .foregroundStyle(manager.hasFreshECG ? Color.recorderTint : .orange)
                    .lineLimit(2)
                Spacer(minLength: 0)
                pulse
                if wide { EventControl(compact: true).frame(maxWidth: 215) }
            }
            if let error = manager.recordingError {
                Text(error.text(using: language)).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            LiveECGGraphView(trace: trace, wide: wide)
            if !wide { EventControl() }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var pulse: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "heart.fill").font(.caption).foregroundStyle(.red)
            Text(manager.currentHR > 0 ? "\(manager.currentHR)" : "—")
                .font(.system(.title, design: .rounded, weight: .semibold)).monospacedDigit()
                .accessibilityIdentifier("measurement.heartRate")
            Text(language.text("bpm")).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var sensorHeader: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 14))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                Label(status, systemImage: manager.hasFreshECG ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(manager.hasFreshECG ? Color.recorderTint : .orange)
                    .accessibilityIdentifier("recorder.status")
                Text(language.text("\(manager.deviceId) · \(manager.batteryLevel.map { language.text("Battery \($0)%") } ?? language.text("Battery —"))"))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) {
                pulse
                VStack(alignment: .leading, spacing: 4) {
                    rateExtreme(manager.liveMaximumHR, symbol: "arrow.up", label: language.text("Highest heart rate"))
                    rateExtreme(manager.liveMinimumHR, symbol: "arrow.down", label: language.text("Lowest heart rate"))
                }
            }
        }
        .padding(.horizontal, 4)
    }

    private func rateExtreme(_ rate: UInt8?, symbol: String, label: String) -> some View {
        let value = rate.map(String.init) ?? "—"
        return Label(value, systemImage: symbol)
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .accessibilityLabel(label).accessibilityValue(value)
    }

    private var recoveryDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            if manager.isStreaming {
                Text(language.text("The recording stays open while reconnecting. No ECG is saved during the connection gap."))
            }
            if let last = manager.lastECGReceivedAt {
                LabeledContent(language.text("Last ECG"), value: last.formatted(date: .omitted, time: .standard))
            }
            if let deadline = manager.recoveryEndsAt {
                LabeledContent(language.text("Retrying until"), value: deadline.formatted(date: .omitted, time: .standard))
            }
            Button(language.text("Cancel reconnection")) { manager.disconnect() }
                .frame(minHeight: 44).accessibilityIdentifier("recorder.cancelConnection")
        }.font(.subheadline).recorderCard()
    }

    private var measurements: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent(language.text("Latest RR interval"),
                           value: manager.lastRRInterval > 0 ? language.text("\(manager.lastRRInterval) ms") : "—")
            LabeledContent(language.text("RR variability · RMSSD"),
                           value: manager.rmssdAvailable ? String(format: language.text("%.1f ms"), locale: language.locale, manager.currentRMSSD) : "N/A")
            if let contact = manager.sensorContact {
                LabeledContent(language.text("Skin contact"), value: contact ? language.text("Detected") : language.text("Lost"))
            }
            if let reason = manager.variability.reason(language) {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
        }.monospacedDigit().recorderCard()
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "sensor")
                        .font(.title2).foregroundStyle(.teal)
                        .padding(12).background(.teal.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(language.text("POLAR H10")).font(.caption.weight(.semibold)).tracking(1.5).foregroundStyle(.secondary)
                    Text(status).font(.headline).accessibilityIdentifier("recorder.status")
                }
            }
            Text(language.text("Wear the strap with moistened electrodes and keep your iPhone nearby."))
                .font(.subheadline).foregroundStyle(.secondary)
            if manager.isConnecting {
                HStack {
                    ProgressView()
                    Text(language.text("Connecting…")).font(.subheadline)
                    Spacer()
                    Button(language.text("Cancel")) { manager.disconnect() }
                        .accessibilityIdentifier("recorder.cancelConnection")
                }
            } else {
                Button { manager.autoConnect() } label: {
                    Label(language.text("Connect Polar H10"), systemImage: "antenna.radiowaves.left.and.right")
                        .frame(maxWidth: .infinity).padding(.vertical, 7)
                }
                .buttonStyle(.borderedProminent).tint(.recorderAccent).accessibilityIdentifier("recorder.connect")
                .disabled(manager.bluetoothAvailable == false || manager.isDisconnecting)
                Button(language.text("Choose a different H10")) { manager.searchForSensors() }
                    .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
                    .disabled(manager.bluetoothAvailable == false || manager.isDisconnecting)
            }
            Text(language.text("Start here. Match the printed sensor ID before accepting a pairing request."))
                .font(.caption).foregroundStyle(.secondary)
        }.recorderCard()
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(language.text("Capture the moment"), systemImage: "flag.fill")
                .font(.title3.weight(.semibold)).foregroundStyle(Color.recorderTint)
            Text(language.text("Keep the strap connected. When you notice a symptom, tap Mark event to save the surrounding ECG."))
            HStack(spacing: 0) {
                capturePeriod(language.text("30 sec"), caption: language.text("before the press"))
                Image(systemName: "flag.circle.fill").font(.title).foregroundStyle(Color.recorderTint)
                capturePeriod(language.text("15 sec"), caption: language.text("after the press"))
            }
            Text(language.text("The earlier portion is available only after the sensor has been streaming for that long."))
                .font(.caption).foregroundStyle(.secondary)
        }.recorderCard()
    }

    private func capturePeriod(_ value: String, caption: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }
}

extension Color {
    static let recorderAccent = Color(red: 0.04, green: 0.40, blue: 0.37)
    static let recorderTint = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.35, green: 0.85, blue: 0.78, alpha: 1)
            : UIColor(red: 0.04, green: 0.40, blue: 0.37, alpha: 1)
    })
}

extension View {
    func recorderCard() -> some View {
        self.padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
    }
}

struct MeasurementHelpView: View {
    @Environment(\.appLocalization) private var language
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section(language.text("ECG and event marks")) {
                    Text(language.text("The curve is one ECG channel from your strap. Mark event saves a clip and records when you pressed the button. A mark is your observation, not an automatic finding."))
                    Text(language.text("Gaps show missing or flagged measurements. A short display delay keeps the live trace steady. The bold horizontal line is zero mV. Select a fixed scale to compare amplitudes."))
                    Text(language.text("Tap a trace for detail. Hold to read a sample. Filters affect the preview only. Smoothing may change peaks. The noise hint cannot assess every disturbance."))
                    Text(language.text("Rotate to landscape for full screen. Drag the trace to review recent ECG, pinch to zoom and double-tap to return to live. Mark event always records the time of the press."))
                }
                Section(language.text("Heart rate")) {
                    Text(language.text("Heart rate and RR intervals come from the strap. The arrows show the highest and lowest live readings. A dash means no current value is available."))
                }
                Section(language.text("RR variability · RMSSD")) {
                    Text(language.text("RMSSD describes the differences between successive RR intervals. The estimate uses the latest 30 seconds. N/A appears for intervals outside 300–2000 ms or changes over 20% from the previous interval."))
                    Text(language.text("Movement and irregular or missed beats can strongly affect RMSSD. This live value is not a recovery or health score."))
                }
            }
            .navigationTitle(language.text("Reading the data")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(language.text("Done")) { dismiss() } } }
        }.tint(.recorderTint)
    }
}
