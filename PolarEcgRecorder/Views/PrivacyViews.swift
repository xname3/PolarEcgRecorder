import SwiftUI
import LocalAuthentication

private enum DeviceAccess {
    static func authorize(_ l: AppLocalization, context: LAContext) async throws -> Bool {
        try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                         localizedReason: l.text("Unlock your private ECG data"))
    }
}

/// Protected descendants, including sheets and navigation links, are constructed
/// only after authentication. Leaving the app discards the authorization.
struct PrivateContent<Content: View>: View {
    @Environment(\.appLocalization) private var l
    @Environment(\.scenePhase) private var phase
    @AppStorage("protectRecords") private var required = false
    @State private var unlocked = false
    @State private var context: LAContext?
    @State private var failed = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        Group {
            if !required || unlocked {
                content().privacySensitive()
            } else {
                ContentUnavailableView {
                    Label(l.text("Private records"), systemImage: "lock.fill")
                } description: {
                    if failed { Text(l.text("Authentication was cancelled or unavailable.")) }
                } actions: {
                    Button(l.text("Unlock")) { Task { await unlock() } }
                        .disabled(context != nil)
                }
                .task { if !failed { await unlock() } }
            }
        }
        .onChange(of: phase) { _, value in
            if value == .background {
                context?.invalidate()
                context = nil
                unlocked = false
                failed = true
            }
        }
    }

    private func unlock() async {
        guard required, context == nil, !unlocked, phase != .background else { return }
        let attempt = LAContext()
        context = attempt
        let accepted = (try? await DeviceAccess.authorize(l, context: attempt)) == true
        guard context === attempt, phase != .background else { return }
        context = nil
        unlocked = accepted
        failed = !accepted
    }
}

struct AccessSettingsSection: View {
    @Environment(\.appLocalization) private var l
    @AppStorage("protectRecords") private var required = false
    @State private var checking = false
    @State private var failed = false

    var body: some View {
        Section {
            NavigationLink {
                PrivateContent { ProfileEditor() }
            } label: {
                Label(l.text("Personal profile"), systemImage: "person.crop.circle")
            }
            Toggle(l.text("Require device authentication"), isOn: Binding(get: { required }, set: toggle))
                .disabled(checking)
            if failed {
                Text(l.text("Authentication was cancelled or unavailable.")).foregroundStyle(.secondary)
            }
        } header: {
            Text(l.text("Privacy"))
        } footer: {
            Text(l.text("Protects history, profile, notes and exports. Live ECG and the Event button remain available. Shared copies are outside the app lock."))
        }
    }

    private func toggle(_ enabled: Bool) {
        guard !checking else { return }
        checking = true
        Task {
            let accepted = (try? await DeviceAccess.authorize(l, context: LAContext())) == true
            if accepted { required = enabled }
            failed = !accepted
            checking = false
        }
    }
}

struct ProfileEditor: View {
    @Environment(\.appLocalization) private var l
    @Environment(\.dismiss) private var dismiss
    @Environment(\.timeZone) private var timeZone
    @State private var profile = PersonalProfile()
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                TextField(l.text("Name"), text: $profile.name)
                    .textContentType(.name)
                Toggle(l.text("Date of birth"), isOn: Binding(get: { profile.birthDate != nil }, set: {
                    profile.birthDate = $0 ? BirthDate(.now, timeZone: timeZone) : nil
                })).accessibilityIdentifier("profile.includeBirthDate")
                if let birth = Binding($profile.birthDate) {
                    DatePicker(l.text("Date of birth"), selection: Binding(
                        get: { birth.wrappedValue.pickerDate },
                        set: { birth.wrappedValue = BirthDate($0, timeZone: .gmt) }
                    ), in: ...BirthDate(.now, timeZone: timeZone).pickerDate, displayedComponents: .date)
                    .environment(\.timeZone, .gmt)
                    .accessibilityIdentifier("profile.birthDate")
                }
                TextField(l.text("Sex"), text: $profile.sex)
            } footer: {
                Text(l.text("All fields are optional. Choose which details to include when creating a report."))
            }
            Section {
                TextField(l.text("Medications"), text: $profile.medications, axis: .vertical)
                TextField(l.text("Known conditions"), text: $profile.conditions, axis: .vertical)
                TextField(l.text("Notes"), text: $profile.notes, axis: .vertical)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle(l.text("Personal profile"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(l.text("Save")) {
                do { try PersonalRecords.shared.save(profile); dismiss() }
                catch { self.error = error.localizedDescription }
            }.disabled(!loaded)
        }
        .onAppear {
            guard !loaded else { return }
            do { profile = try PersonalRecords.shared.profile(); loaded = true }
            catch { self.error = error.localizedDescription }
        }
    }
}
