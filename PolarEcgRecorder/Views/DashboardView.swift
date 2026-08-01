import SwiftUI

struct DashboardView: View {
    @ObservedObject private var polarManager = PolarManager.shared
    @StateObject private var eventState   = EventState()
    @AppStorage("showPopupHelp") private var showPopupHelp: Bool = true
    @State private var activeHelpItem: HelpItem? = nil

    enum HelpItem: Identifiable {
        case rmssd, rr, hrvStatus, hrZone
        var id: Self { self }
        
        var title: String {
            switch self {
            case .rmssd: return "RMSSD (HRV)"
            case .rr: return "RR Interval"
            case .hrvStatus: return "HRV Status"
            case .hrZone: return "HR Zone"
            }
        }
        
        var description: String {
            switch self {
            case .rmssd:
                return "Root Mean Square of Successive Differences. The primary time-domain index of heart rate variability (HRV) reflecting parasympathetic (vagus nerve) activity. Higher values typically indicate better recovery and lower stress."
            case .rr:
                return "The time duration between two consecutive heartbeats (R-peaks on the ECG) in milliseconds. This value naturally fluctuates beat-by-beat."
            case .hrvStatus:
                return "A qualitative interpretation of your current RMSSD value. Indicates whether your HRV is Low (stress/fatigue), Normal (balanced), or High (excellent recovery)."
            case .hrZone:
                return "Your current Heart Rate Zone based on your maximum heart rate setting. (Z1: 50-60%, Z2: 60-70%, Z3: 70-80%, Z4: 80-90%, Z5: 90-100%)"
            }
        }
    }

    @AppStorage("livePreviewEnabled") private var livePreviewEnabled: Bool = true

    @State private var sessionStartTime: Date? = nil

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {

                // ── Device header ────────────────────────────────────────────
                HStack {
                    Image(systemName: "heart.fill")
                        .foregroundColor(.red)
                        .font(.largeTitle)
                    VStack(alignment: .leading) {
                        Text(polarManager.isConnected
                             ? "H10: \(polarManager.deviceId)" : "Not Connected")
                            .font(.headline)
                        if polarManager.isConnected {
                            Text("Battery: \(polarManager.batteryLevel == 0 ? "Loading…" : "\(polarManager.batteryLevel)%")")
                                .font(.subheadline).foregroundColor(.gray)
                        }
                    }
                    Spacer()
                    Text("\(polarManager.currentHR) BPM")
                        .font(.system(size: 36, weight: .bold))
                        .foregroundColor(polarManager.isConnected ? .primary : .gray)
                }
                .padding()
                .background(RoundedRectangle(cornerRadius: 15).fill(Color(.systemGray6)))
                .padding(.horizontal)

                if polarManager.isConnected {
                    HStack(spacing: 0) {
                        HRVStatCell(
                            icon: "flame.fill",
                            iconColor: currentHRZoneColor,
                            title: "HR Zone",
                            value: currentHRZoneLabel,
                            unit: ""
                        )
                        .contentShape(Rectangle())
                        .onLongPressGesture {
                            if showPopupHelp { activeHelpItem = .hrZone }
                        }
                        Divider().frame(height: 44)
                        
                        HRVStatCell(
                            icon: "waveform.path.ecg",
                            iconColor: rmssdColor,
                            title: "RMSSD",
                            value: polarManager.currentRMSSD > 0
                                   ? "\(Int(polarManager.currentRMSSD))" : "—",
                            unit: "ms"
                        )
                        .contentShape(Rectangle())
                        .onLongPressGesture {
                            if showPopupHelp { activeHelpItem = .rmssd }
                        }
                        Divider().frame(height: 44)
                        HRVStatCell(
                            icon: "timer",
                            iconColor: .blue,
                            title: "RR Interval",
                            value: polarManager.lastRRInterval > 0
                                   ? "\(polarManager.lastRRInterval)" : "—",
                            unit: "ms"
                        )
                        .contentShape(Rectangle())
                        .onLongPressGesture {
                            if showPopupHelp { activeHelpItem = .rr }
                        }
                        Divider().frame(height: 44)
                        HRVStatCell(
                            icon: "chart.bar.fill",
                            iconColor: rmssdColor,
                            title: "HRV Status",
                            value: rmssdLabel,
                            unit: ""
                        )
                        .contentShape(Rectangle())
                        .onLongPressGesture {
                            if showPopupHelp { activeHelpItem = .hrvStatus }
                        }
                    }
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 15).fill(Color(.systemGray6)))
                    .padding(.horizontal)
                }

                // ── ECG Canvas ────────────────────────────────────────────────
                LiveECGGraphView()
                    .padding(.horizontal)

                // ── Controls ──────────────────────────────────────────────────
                HStack(spacing: 12) {
                    if polarManager.isConnected {
                        Button { polarManager.isStreaming ? stopSession() : startSession() } label: {
                            Text(polarManager.isStreaming ? "STOP" : "START RECORDING")
                                .font(.headline).foregroundColor(.white)
                                .frame(maxWidth: .infinity).padding()
                                .background(polarManager.isStreaming ? Color.red : Color.green)
                                .cornerRadius(10)
                        }
                        .disabled(polarManager.isEventRecording)

                        Button { polarManager.disconnect() } label: {
                            Text("Disconnect").foregroundColor(.red).padding()
                                .background(Color(.systemGray6)).cornerRadius(10)
                        }
                    } else {
                        VStack(spacing: 8) {
                            if polarManager.isConnecting {
                                HStack {
                                    ProgressView().progressViewStyle(CircularProgressViewStyle(tint: .white))
                                        .padding(.trailing, 8)
                                    Text("CONNECTING...")
                                        .font(.headline).foregroundColor(.white)
                                }
                                .frame(maxWidth: .infinity).padding()
                                .background(Color.blue.opacity(0.7)).cornerRadius(10)
                            } else {
                                Button { polarManager.autoConnect() } label: {
                                    Text("CONNECT POLAR H10")
                                        .font(.headline).foregroundColor(.white)
                                        .frame(maxWidth: .infinity).padding()
                                        .background(Color.blue).cornerRadius(10)
                                }
                            }
                            
                            if polarManager.connectionFailed {
                                Text("Connection failed after 1 minute. If the H10 is paired in iOS Settings > Bluetooth, please select 'Forget This Device' there and try again.")
                                    .font(.caption)
                                    .bold()
                                    .foregroundColor(.white)
                                    .multilineTextAlignment(.center)
                                    .padding(10)
                                    .background(Color.red.opacity(0.9))
                                    .cornerRadius(8)
                                    .padding(.horizontal)
                            }
                        }
                    }
                }
                .padding(.horizontal)

                // Status
                Group {
                    if polarManager.isStreaming {
                        if let start = sessionStartTime {
                            HStack(spacing: 4) {
                                Text("Recording:")
                                Text(start, style: .timer)
                            }
                            .font(.system(.body, design: .monospaced)).foregroundColor(.green)
                        } else {
                            Text("Recording...")
                                .font(.system(.body, design: .monospaced)).foregroundColor(.green)
                        }
                    } else if polarManager.isEventRecording {
                        Text("⚠️ SAVING EVENT (−30 s / +15 s)…")
                            .font(.system(.body, design: .monospaced)).foregroundColor(.orange).bold()
                    } else {
                        Text("Live Preview (5 s)").font(.subheadline).foregroundColor(.gray)
                    }
                }

                Spacer()

                // ── MARK EPISODE ───────────────────────────────────────────────
                Button {
                    eventState.triggerEvent()
                    StorageManager.shared.markEvent()
                    UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                    if !polarManager.isStreaming { polarManager.startEventRecordingWindow() }
                } label: {
                    VStack {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 40))
                        Text("MARK EPISODE").font(.title2.bold())
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 36)
                    .background(Color.orange).cornerRadius(20)
                }
                .padding(.horizontal)
                .disabled(!polarManager.isConnected)
                .opacity(polarManager.isConnected ? 1 : 0.5)
            }
            .navigationTitle("Polar ECG")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack {
                        NavigationLink(destination: SettingsView()) {
                            Image(systemName: "gear").font(.title3).foregroundColor(.blue)
                        }
                        NavigationLink(destination: HistoryView()) {
                            Image(systemName: "folder.fill").font(.title3).foregroundColor(.blue)
                        }
                    }
                }
            }
            .onAppear {
                StorageManager.shared.eventState = eventState
            }
            .alert(item: $activeHelpItem) { item in
                Alert(
                    title: Text(item.title),
                    message: Text(item.description),
                    dismissButton: .default(Text("OK"))
                )
            }
        }
    }

    // MARK: - HRV helpers
    private var rmssdColor: Color {
        let v = polarManager.currentRMSSD
        guard v > 0 else { return .gray }
        if v < 20 { return .red }
        if v < 50 { return .orange }
        return .green
    }
    private var rmssdLabel: String {
        let v = polarManager.currentRMSSD
        guard v > 0 else { return "—" }
        if v < 20 { return "Low" }
        if v < 50 { return "Normal" }
        return "High"
    }
    
    private var currentHRZonePercent: Double {
        let maxHRSetting = UserDefaults.standard.integer(forKey: "userMaxHR")
        let userMaxHR = maxHRSetting > 50 ? Double(maxHRSetting) : 190.0
        return Double(polarManager.currentHR) / userMaxHR
    }
    
    private var currentHRZoneColor: Color {
        guard polarManager.currentHR > 0 else { return .gray }
        let p = currentHRZonePercent
        if p >= 0.90 { return .red }
        if p >= 0.80 { return .orange }
        if p >= 0.70 { return .green }
        if p >= 0.60 { return .blue }
        return .gray
    }
    
    private var currentHRZoneLabel: String {
        guard polarManager.currentHR > 0 else { return "—" }
        let p = currentHRZonePercent
        if p >= 0.90 { return "Z5" }
        if p >= 0.80 { return "Z4" }
        if p >= 0.70 { return "Z3" }
        if p >= 0.60 { return "Z2" }
        if p >= 0.50 { return "Z1" }
        return "Rest"
    }    // MARK: - Session
    private func startSession() {
        polarManager.startStreaming()
        StorageManager.shared.startNewSession()   // single authoritative call
        sessionStartTime = Date()
    }
    private func stopSession() {
        polarManager.stopStreaming()
        StorageManager.shared.stopSession()
        sessionStartTime = nil
    }
}

// MARK: - HRV stat cell
struct HRVStatCell: View {
    let icon: String; let iconColor: Color
    let title: String; let value: String; let unit: String

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.caption).foregroundColor(iconColor)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.title3.bold())
                if !unit.isEmpty { Text(unit).font(.caption2).foregroundColor(.secondary) }
            }
            Text(title).font(.caption2).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
