import SwiftUI

struct SettingsView: View {
    @AppStorage("reportIdentification") private var reportIdentification: String = ""
    @AppStorage("livePreviewEnabled") private var livePreviewEnabled: Bool = true
    @AppStorage("preventSleep") private var preventSleep: Bool = false
    @AppStorage("userMaxHR") private var userMaxHR: Int = 190
    @AppStorage("widgetUpdateInterval") private var widgetUpdateInterval: Int = 15
    @AppStorage("powerlineFilterMode") private var powerlineFilterMode: Int = 0
    @AppStorage("corruptedPacketHandling") private var corruptedPacketHandling: Int = 0
    @AppStorage("showPopupHelp") private var showPopupHelp: Bool = true
    
    @State private var showingCorruptPacketInfo = false
    var body: some View {
        Form {
            Section(header: Text("PDF Report Settings"), footer: Text("This text will be printed in the header of your exported comprehensive PDF report.")) {
                TextField("E.g. John Doe, +1 555-1234", text: $reportIdentification)
            }
            
            Section(header: Text("Dashboard"), footer: Text("Live Preview continuously streams and draws ECG data even when you are not recording. Disabling this saves significant battery on both the iPhone and the Polar sensor.")) {
                Toggle("Live preview when not recording", isOn: $livePreviewEnabled)
            }
            
            Section(header: Text("Display"), footer: Text("Prevents the iPhone screen from dimming/locking, and enables explanatory popups when holding down dashboard metrics.")) {
                Toggle("Prevent sleep phone", isOn: $preventSleep)
                Toggle("Popup Help (Long-Press)", isOn: $showPopupHelp)
            }
            
            Section(header: Text("Athlete Profile"), footer: Text("Configure your maximum heart rate to accurately calculate HR zones and track your sports performance.")) {
                Stepper("Maximum Heart Rate: \(userMaxHR) BPM", value: $userMaxHR, in: 100...220, step: 1)
            }
            
            Section(header: Text("Widget Settings"), footer: Text("Set how often the Apple Watch / iPhone widget updates the current heart rate and zone. More frequent updates may consume more battery.")) {
                Picker("Update Interval", selection: $widgetUpdateInterval) {
                    Text("5 seconds").tag(5)
                    Text("10 seconds").tag(10)
                    Text("15 seconds").tag(15)
                    Text("30 seconds").tag(30)
                }
            }
            
            Section(header: Text("Signal Processing"), footer: Text("Applies a notch filter to remove electrical mains interference. At 130 Hz, 60 Hz noise aliases directly into the QRS frequency band (~10 Hz).")) {
                Picker("Powerline Filter", selection: $powerlineFilterMode) {
                    Text("Off").tag(0)
                    Text("50 Hz (Europe/Asia)").tag(1)
                    Text("60 Hz (Americas)").tag(2)
                }
            }
            
            Section(header: Text("Advanced"), footer: Text("Determines how the app handles corrupted samples (e.g., when the Bluetooth connection is poor).")) {
                HStack {
                    Picker("Corrupt Packet Handling", selection: $corruptedPacketHandling) {
                        Text("Store + Flag (Recommended)").tag(0)
                        Text("Drop Silently").tag(1)
                        Text("Interpolate").tag(2)
                    }
                    
                    Button(action: { showingCorruptPacketInfo = true }) {
                        Image(systemName: "info.circle")
                            .foregroundColor(.blue)
                    }
                    .buttonStyle(.borderless)
                    .popover(isPresented: $showingCorruptPacketInfo) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Corrupt Packet Handling")
                                .font(.headline)
                            Text("When the Bluetooth connection degrades, some ECG samples may arrive corrupted.")
                            Text("• **Store + Flag**: Writes them to the CSV with a CORRUPT marker but excludes them from real-time analysis.")
                            Text("• **Drop**: Discards them entirely.")
                            Text("• **Interpolate**: Replaces them with the last valid value.")
                            Button("Close") { showingCorruptPacketInfo = false }
                                .padding(.top, 5)
                        }
                        .padding()
                        .frame(maxWidth: 300)
                    }
                }
            }
            
            Section(header: Text("Legal & Privacy")) {
                NavigationLink(destination: DisclaimerView()) {
                    HStack {
                        Image(systemName: "hand.raised.fill")
                            .foregroundColor(.orange)
                        Text("Disclaimer & Privacy Policy")
                    }
                }
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct DisclaimerView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Group {
                    Text("Medical Disclaimer")
                        .font(.title3.bold())
                        .foregroundColor(.primary)
                    
                    Text("This application is for informational, fitness, and educational purposes only. It is designed to work with the Polar H10 heart rate sensor, which functions as a single-lead ECG monitor.")
                        .font(.body)
                        .foregroundColor(.secondary)
                    
                    Text("This app does NOT replace professional medical advice, clinical diagnosis, treatment, or hospital-grade ECG equipment. It cannot detect heart attacks (myocardial infarction), heart failure, stroke, or any acute cardiac emergencies.")
                        .font(.body)
                        .foregroundColor(.secondary)
                    
                    Text("If you feel unwell, experience chest pain, shortness of breath, pressure, or any symptoms you attribute to your heart, please seek immediate emergency medical care.")
                        .font(.body)
                        .foregroundColor(.secondary)
                }
                
                Divider()
                
                Group {
                    Text("Data Privacy Policy")
                        .font(.title3.bold())
                        .foregroundColor(.primary)
                    
                    Text("Your privacy is absolute. All recorded ECG, Heart Rate (HR), and HRV data are processed and stored strictly locally on your device in CSV format.")
                        .font(.body)
                        .foregroundColor(.secondary)
                    
                    Text("No personal information, health telemetry, or physiological records are ever transmitted to external servers, cloud databases, or shared with third parties. You have total and exclusive control over your files.")
                        .font(.body)
                        .foregroundColor(.secondary)
                }
            }
            .padding()
        }
        .navigationTitle("Disclaimer & Privacy")
        .navigationBarTitleDisplayMode(.inline)
    }
}
