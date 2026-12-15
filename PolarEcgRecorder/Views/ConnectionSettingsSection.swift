import SwiftUI
import UserNotifications
import UIKit

struct ConnectionSettingsSection: View {
    @Environment(\.appLocalization) private var localization
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @AppStorage(H10RecoveryPolicy.strapKey) private var strap = ""
    @AppStorage(H10RecoveryPolicy.retryKey) private var interval = H10RecoveryPolicy.defaultRetrySeconds
    @AppStorage(H10RecoveryPolicy.windowKey) private var minutes = H10RecoveryPolicy.defaultWindowMinutes
    @AppStorage(H10RecoveryPolicy.alertKey) private var alerts = false
    @State private var permissionDenied = false
    @State private var requesting = false
    @State private var confirmation = false

    var body: some View {
        Section {
            if H10Sensor.validID(strap) {
                LabeledContent(localization.text("Remembered strap"), value: strap)
                Button(localization.text("Forget this strap"), role: .destructive) { confirmation = true }
                    .accessibilityIdentifier("settings.forgetStrap")
                    .confirmationDialog(localization.text("Forget H10 \(strap)?"), isPresented: $confirmation, titleVisibility: .visible) {
                        Button(localization.text("Forget this strap"), role: .destructive) {
                            PolarManager.shared.forgetRememberedStrap()
                        }
                    } message: {
                        Text(localization.text("This clears the selection in this app. Monitoring and iPhone Bluetooth pairing are unchanged."))
                    }
            }
            Picker(localization.text("Retry interval"), selection: $interval) {
                ForEach(H10RecoveryPolicy.retryOptions, id: \.self) { seconds in
                    Text(localization.text("\(seconds) s")).tag(seconds)
                }
            }.accessibilityIdentifier("settings.retryInterval")
            Picker(localization.text("Try reconnecting for"), selection: $minutes) {
                ForEach(H10RecoveryPolicy.windowOptions, id: \.self) { value in
                    Text(value < 60 ? localization.text("\(value) min") : localization.text("\(value / 60) h")).tag(value)
                }
            }.accessibilityIdentifier("settings.recoveryWindow")
            Toggle(localization.text("Notify after 30 s without ECG"), isOn: Binding(
                get: { alerts },
                set: { enabled in
                    if enabled { requestPermission() }
                    else {
                        alerts = false
                        PolarManager.shared.cancelInterruptionAlert()
                    }
                }
            ))
            .disabled(requesting)
            .accessibilityIdentifier("settings.interruptionAlert")
            if permissionDenied {
                Text(localization.text("Notifications are disabled for this app."))
                    .font(.footnote).foregroundStyle(.secondary)
                Button(localization.text("Open notification settings")) {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            }
        } header: {
            Text(localization.text("H10 connection"))
        } footer: {
            Text(localization.text("Changes apply from the next interruption. iOS may delay retries on the Lock Screen. Frequent retries can use more battery."))
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            permissionDenied = settings.authorizationStatus == .denied
            if permissionDenied { alerts = false }
        }
    }

    private func requestPermission() {
        requesting = true
        Task {
            defer { requesting = false }
            let granted = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            alerts = granted == true
            permissionDenied = !alerts
        }
    }
}
