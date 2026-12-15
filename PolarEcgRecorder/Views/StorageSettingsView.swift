import SwiftUI
import UniformTypeIdentifiers

struct StorageSettingsView: View {
    @Environment(\.appLocalization) private var l
    @Environment(\.scenePhase) private var phase
    @AppStorage("retentionDays") private var days = 0
    @State private var proposed = 0
    @State private var confirming = false
    @State private var usage = StorageUsage()
    @State private var backup: TemporaryShareFile?
    @State private var backupTask: Task<Void, Never>?
    @State private var importing = false
    @State private var modifyingStorage = false
    @State private var message: String?

    private var busy: Bool { modifyingStorage || backupTask != nil }

    var body: some View {
        Form {
            Section {
                LabeledContent(l.text("Local data"), value: PrivateFiles.format(usage.used))
                LabeledContent(l.text("Available space"), value: usage.available.map(PrivateFiles.format) ?? "—")
            }
            Section {
                Picker(l.text("Keep continuous recordings"), selection: Binding(get: { days }, set: select)) {
                    Text(l.text("Until I delete them")).tag(0)
                    ForEach([7, 14, 30, 90], id: \.self) { days in
                        Text(l.text("\(days) days")).tag(days)
                    }
                }
            } footer: {
                Text(l.text("Automatic cleanup only removes completed continuous recordings. Event clips and notes are kept."))
            }
            Section {
                Button(l.text("Create personal backup")) { createBackup() }
                Button(l.text("Restore personal backup")) { importing = true }
                if busy { ProgressView() }
                if let message { Text(message).font(.footnote) }
            } header: {
                Text(l.text("Personal backup"))
            } footer: {
                Text(l.text("Includes closed recordings, event notes and your profile. This file is unencrypted. Store it privately and restore only your own backups. Existing files are never overwritten. The app requests exclusion from device backups."))
            }
        }
        .navigationTitle(l.text("Storage and personal backups"))
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busy)
        .confirmationDialog(l.text("Delete older continuous recordings?"), isPresented: $confirming, titleVisibility: .visible) {
            Button(l.text("Delete older than \(proposed) days"), role: .destructive) {
                let confirmedDays = proposed
                days = confirmedDays
                modifyStorage {
                    try StorageManager.shared.removeExpired(days: confirmedDays)
                }
            }
        }
        .sheet(item: $backup) { TemporaryShare(file: $0) }
        .onDisappear { backupTask?.cancel() }
        .onChange(of: phase) { _, phase in
            if phase == .background { backupTask?.cancel() }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { selection in
            do {
                let url = try selection.get()
                let manager = PolarManager.shared
                guard !manager.isStreaming, !manager.isFinishingRecording, !manager.isEventRecording else {
                    throw PersonalBackup.Problem.unavailable
                }
                modifyStorage {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    try PersonalBackup.restore(from: url)
                }
            } catch { message = error.localizedDescription }
        }
    }

    private func select(_ value: Int) {
        if value == 0 { days = 0 }
        else { proposed = value; confirming = true }
    }

    private func createBackup() {
        guard !busy else { return }
        message = nil
        backupTask = Task(priority: .userInitiated) {
            defer { backupTask = nil }
            do {
                let file = try await PersonalBackup.prepareForSharing()
                try Task.checkCancellation()
                backup = file
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    // Restore and confirmed retention changes must finish even if the view closes.
    private func modifyStorage(_ work: @escaping @Sendable () throws -> Void) {
        modifyingStorage = true
        message = nil
        Task {
            do {
                try await Task.detached(priority: .userInitiated, operation: work).value
                message = l.text("Completed successfully.")
                usage = StorageUsage()
            } catch { message = error.localizedDescription }
            modifyingStorage = false
        }
    }
}
