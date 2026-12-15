import SwiftUI

struct SensorPickerView: View {
    @Environment(\.appLocalization) private var localization
    @ObservedObject var manager: PolarManager
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(localization.text("Select the ID printed on your H10. Keep the strap on with moistened electrodes while connecting."))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(localization.text("If iPhone asks to pair, verify the sensor ID. Cancel if you are unsure which strap is yours."))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Section(localization.text("Nearby H10 sensors")) {
                    if manager.nearbySensors.isEmpty {
                        Label(manager.isScanning ? localization.text("Looking for your strap…") : localization.text("No H10 detected"), systemImage: "sensor")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(manager.nearbySensors) { sensor in
                        Button { manager.selectSensor(sensor.id) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "sensor.fill").font(.title2).foregroundStyle(.teal)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(localization.text("Polar H10 · \(sensor.id)")).font(.headline)
                                    Text(sensor.connectable ? localization.text("Available to connect") : localization.text("Detected, but not accepting connections"))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                if sensor.connectable { Image(systemName: "chevron.right").font(.caption) }
                            }.padding(.vertical, 6)
                        }
                        .disabled(!sensor.connectable)
                        .accessibilityIdentifier("sensor.\(sensor.id)")
                    }
                }
                if manager.isScanning {
                    HStack { ProgressView(); Text(localization.text("Searching for up to 20 seconds…")).font(.subheadline) }
                }
                if let message = manager.discoveryMessage, !message.isEmpty {
                    Text(message.text(using: localization)).font(.subheadline).foregroundStyle(.secondary)
                }
                Button(manager.isScanning ? localization.text("Restart search") : localization.text("Search again")) { manager.searchForSensors() }
                Section(localization.text("If your strap does not appear")) {
                    Text(localization.text("Start the connection here. If your H10 is busy, close other apps using it and check the sensor battery."))
                    Text(localization.text("H10 can use two Bluetooth connections when its dual-connection setting is enabled in Polar Flow or Beat. This does not guarantee two simultaneous ECG streams."))
                    Text(localization.text("If a sensor becomes available after this search, search again to refresh the list."))
                    Text(localization.text("When finished, use Disconnect sensor in the app before detaching the sensor from the strap."))
                }.font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle(localization.text("Choose your H10")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(localization.text("Cancel")) { manager.cancelSensorSelection() } } }
        }.tint(.recorderTint)
    }
}
