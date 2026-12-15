import SwiftUI

struct SettingsView: View {
    @Environment(\.appLocalization) private var localization

    private var supportURL: URL {
        let site = URL(string: "https://ecg-event-recorder.bold-mint-6720.chatgpt.site/")!
        return localization.languageCode == "sk" ? site.appending(path: "sk/") : site
    }

    @AppStorage("promptSymptoms") private var promptSymptoms = true
    @AppStorage("reportAveragingSeconds") private var averaging = 30
    @AppStorage("livePreviewEnabled") private var livePreviewEnabled: Bool = true
    @AppStorage("preventSleep") private var preventSleep: Bool = false
    @AppStorage("preventLandscapeSleep") private var preventLandscapeSleep = false
    @AppStorage("widgetUpdateInterval") private var widgetUpdateInterval: Int = 15
    @AppStorage("appLanguage") private var language = "system"
    @AppStorage("appTheme") private var theme = "system"
    
    @State private var showHelp = false

    var body: some View {
        Form {
            Section(localization.text("Language and appearance")) {
                Picker(localization.text("App language"), selection: $language) {
                    Text(localization.text("Follow system")).tag("system")
                    Text(verbatim: "Slovenčina").tag("sk")
                    Text(verbatim: "English").tag("en")
                }
                .accessibilityIdentifier("settings.language")
                Picker(localization.text("Color theme"), selection: $theme) {
                    Text(localization.text("Automatic")).tag("system")
                    Text(localization.text("Light")).tag("light")
                    Text(localization.text("Dark")).tag("dark")
                }
                .accessibilityIdentifier("settings.theme")
            }
            Section(header: Text(localization.text("Dashboard")), footer: Text(localization.text("Live Preview continuously streams and draws ECG data even when you are not recording. Hiding the preview reduces drawing work. ECG continues streaming to retain the 30 seconds before an event."))) {
                Toggle(localization.text("Live preview when not recording"), isOn: $livePreviewEnabled)
            }
            
            Section(header: Text(localization.text("Display")), footer: Text(localization.text("The first option applies throughout the app. The second keeps the screen awake only while monitoring live ECG in landscape. Recording can continue with the screen locked."))) {
                Toggle(localization.text("Keep screen awake"), isOn: $preventSleep)
                Toggle(localization.text("Keep awake for landscape ECG"), isOn: $preventLandscapeSleep)
                    .accessibilityIdentifier("settings.landscapeAwake")
                    .disabled(preventSleep)
            }
            
            ECGDisplaySettingsSection()
            ConnectionSettingsSection()
            Section(localization.text("Events and reports")) {
                Toggle(localization.text("Ask after saving an event"), isOn: $promptSymptoms)
                Stepper(localization.text("Average heart rate over \(averaging) s"), value: $averaging, in: 15...60)
            }
            AccessSettingsSection()
            Section {
                NavigationLink {
                    PrivateContent { StorageSettingsView() }
                } label: {
                    Label(localization.text("Storage and personal backups"), systemImage: "externaldrive")
                }
            }

            Section(header: Text(localization.text("Lock Screen activity")), footer: Text(localization.text("iOS may delay heart rate updates or end the Live Activity. Open the app to check the current status."))) {
                Picker(localization.text("Update Interval"), selection: $widgetUpdateInterval) {
                    Text(localization.text("5 seconds")).tag(5)
                    Text(localization.text("10 seconds")).tag(10)
                    Text(localization.text("15 seconds")).tag(15)
                    Text(localization.text("30 seconds")).tag(30)
                }
            }
            
            Section(localization.text("ECG recording")) {
                Button(localization.text("Understanding ECG, HR and RMSSD")) { showHelp = true }
                Text(localization.text("Recordings and exports are created on this iPhone. The app records ECG and your observations; it does not classify heart rhythms."))
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section(header: Text(localization.text("About your data"))) {
                NavigationLink(destination: DisclaimerView()) {
                    HStack {
                        Image(systemName: "hand.raised.fill")
                            .foregroundColor(.orange)
                        Text(localization.text("Recording limits & privacy"))
                    }
                }
                Link(localization.text("Full privacy policy"), destination: supportURL.appending(path: "privacy/"))
                Link(localization.text("App support"), destination: supportURL)
                NavigationLink(localization.text("Third-party licenses")) { LicenseNoticesView() }
            }
        }
        .sheet(isPresented: $showHelp) { MeasurementHelpView() }
        .tint(.recorderTint)
        .navigationTitle(localization.text("Settings"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenseNoticesView: View {
    @Environment(\.appLocalization) private var localization
    private static let notices = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    var body: some View {
        ScrollView {
            Text(verbatim: Self.notices ?? localization.text("License text unavailable"))
                .font(.footnote)
                .textSelection(.enabled)
                .padding()
        }
        .navigationTitle(localization.text("Third-party licenses"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct DisclaimerView: View {
    @Environment(\.appLocalization) private var localization
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Group {
                    Text(localization.text("Medical Disclaimer"))
                        .font(.title3.bold())
                        .foregroundColor(.primary)
                    
                    Text(localization.text("This application is for informational, fitness, and educational purposes only. It is designed to work with the Polar H10 heart rate sensor, which provides a single ECG channel via the Polar SDK."))
                        .font(.body)
                        .foregroundColor(.secondary)
                    
                    Text(localization.text("This app does NOT replace professional medical advice, clinical diagnosis, treatment, or hospital-grade ECG equipment. It cannot detect heart attacks (myocardial infarction), heart failure, stroke, or any acute cardiac emergencies."))
                        .font(.body)
                        .foregroundColor(.secondary)
                    
                    Text(localization.text("If you feel unwell, experience chest pain, shortness of breath, pressure, or any symptoms you attribute to your heart, please seek immediate emergency medical care."))
                        .font(.body)
                        .foregroundColor(.secondary)
                }
                
                Divider()
                
                Group {
                    Text(localization.text("Data Privacy Policy"))
                        .font(.title3.bold())
                        .foregroundColor(.primary)
                    
                    Text(localization.text("Recorded ECG, heart rate, RR intervals, and event markers are stored in this app on your device. Processing and PDF/EDF+ generation run locally."))
                        .font(.body)
                        .foregroundColor(.secondary)
                    
                    Text(localization.text("This app has no upload service. Files leave the app when you choose to share or export them. Device backups and the destination you select for sharing are governed by your system and service settings."))
                        .font(.body)
                        .foregroundColor(.secondary)
                }
            }
            .padding()
        }
        .navigationTitle(localization.text("Disclaimer & Privacy"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
