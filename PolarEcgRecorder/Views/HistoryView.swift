import SwiftUI
import UIKit

struct HistoryView: View {
    var body: some View {
        PrivateContent { RecordingList() }
    }
}

private struct RecordingList: View {
    @Environment(\.appLocalization) private var l
    @State private var recordings: [SavedRecording] = []
    @State private var fileToShare: TemporaryShareFile?
    @State private var problem: String?
    @State private var deleting: SavedRecording?
    @State private var showReport = false
    @State private var showOriginals = false
    @State private var refreshing = true

    var body: some View {
        List {
            if refreshing && recordings.isEmpty {
                ProgressView()
            } else if recordings.isEmpty {
                ContentUnavailableView(l.text("Your recordings will appear here"),
                                       systemImage: "waveform.path.ecg.rectangle",
                                       description: Text(l.text("Mark an event or finish a continuous recording to review its ECG and export a report.")))
            } else {
                Section {
                    Button { showReport = true } label: {
                        Label(l.text("Create report"), systemImage: "doc.richtext")
                    }.accessibilityIdentifier("history.report")
                    Button { showOriginals = true } label: {
                        Label(l.text("Export originals"), systemImage: "checklist")
                    }.accessibilityIdentifier("history.originals")
                }
                ForEach(recordings) { recording in
                    RecordingRow(recording: recording, share: share) { deleting = recording }
                }
            }
        }
        .navigationTitle(l.text("Recordings"))
        .tint(.recorderTint)
        .task { await reload() }
        .refreshable { await reload() }
        .sheet(isPresented: $showReport) { ReportSheet() }
        .sheet(isPresented: $showOriginals) { SourceFilePicker(recordings: recordings) }
        .sheet(item: $fileToShare) { file in
            TemporaryShare(file: file)
        }
        .alert(l.text("Recording error"), isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button(l.text("OK"), role: .cancel) {}
        } message: { Text(problem ?? "") }
        .alert(l.text("Delete session?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { recording in
            Button(l.text("Delete"), role: .destructive) {
                Task {
                    do {
                        try await Task.detached(priority: .userInitiated) {
                            try StorageManager.shared.remove(recording)
                        }.value
                    } catch { problem = error.localizedDescription }
                    await reload()
                }
            }
            Button(l.text("Cancel"), role: .cancel) {}
        } message: { recording in
            Text(recording.isEvent
                 ? l.text("Delete this clip? Marks and notes also present in a continuous recording remain there.")
                 : l.text("Delete all parts of this recording and notes saved only here? Separate event clips and their notes will be kept."))
        }
    }

    private func reload() async {
        let items = await Task.detached(priority: .userInitiated) {
            SavedRecording.group(StorageManager.shared.getGroupedSessions())
        }.value
        if !Task.isCancelled { recordings = items; refreshing = false }
    }

    private func share(_ file: SourceFile) {
        Task {
            do {
                fileToShare = TemporaryShareFile(url: try await SourceFile.export([file]))
            } catch { problem = error.localizedDescription }
        }
    }
}

private struct RecordingRow: View {
    @Environment(\.appLocalization) private var l
    let recording: SavedRecording
    let share: (SourceFile) -> Void
    let delete: () -> Void

    var body: some View {
        if let first = recording.parts.first {
            Section {
                if recording.parts.count == 1 {
                    partLink(first)
                } else {
                    DisclosureGroup {
                        ForEach(recording.parts) { part in partLink(part) }
                    } label: {
                        Text(first.sessionDate.formatted(.dateTime.year().month().day().hour().minute().second().locale(l.locale)))
                    }
                }
                DisclosureGroup(l.text("Source files")) {
                    ForEach(recording.parts.flatMap(SourceFile.files)) { file in
                        Button { share(file) } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(file.kind.title(l))
                                    Text(file.name).font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: { Image(systemName: "square.and.arrow.up") }
                        }.accessibilityLabel(l.text("Share \(file.name)"))
                    }
                }
                .font(.subheadline)
            } header: {
                HStack {
                    Label(recording.isEvent ? l.text("Event clip") : l.text("Continuous ECG"),
                          systemImage: recording.isEvent ? "flag.fill" : "waveform.path.ecg")
                    Spacer()
                    Text(PrivateFiles.format(recording.bytes))
                    Button(role: .destructive, action: delete) {
                        Image(systemName: "trash").frame(minWidth: 40, minHeight: 40)
                    }.accessibilityLabel(l.text("Delete"))
                }.textCase(nil)
            }
        }
    }

    private func partLink(_ group: SessionGroup) -> some View {
        NavigationLink {
            SessionDetailView(group: group)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(group.displayName(in: l)).font(.subheadline.weight(.semibold))
                if recording.parts.count > 1 {
                    Text(group.totalSizeString).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ActivityViewController: UIViewControllerRepresentable {
    var activityItems: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        vc.excludedActivityTypes = [.sharePlay]
        return vc
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct TemporaryShare: View {
    let file: TemporaryShareFile

    var body: some View {
        ActivityViewController(activityItems: [file.url])
            .onDisappear { file.discard() }
    }
}

private struct ReportSheet: View {
    @Environment(\.appLocalization) private var l
    var initialGroup: SessionGroup?
    var measurement: ECGMeasurement?
    @State private var profile: [String: String]?
    @State private var notes: [UInt64: SymptomNote] = [:]
    @State private var failure: String?

    var body: some View {
        Group {
            if let profile {
                ReportComposerView(initialGroup: initialGroup, profile: profile, notes: notes, measurement: measurement)
            } else if let failure {
                ContentUnavailableView(l.text("Export failed"), systemImage: "doc", description: Text(failure))
            } else {
                ProgressView()
            }
        }.task {
            do {
                let localization = l
                let data = try await Task.detached {
                    let records = PersonalRecords.shared
                    return try (records.profile().fields(localization), records.notes())
                }.value
                notes = data.1
                profile = data.0
            } catch { failure = error.localizedDescription }
        }
    }
}

private nonisolated struct ReviewedRecording {
    let samples: [ECGSample]
    let filtered: [Double]
    let events: [UInt64]
    let summary: SessionSummary

    let review: ECGReview

    init(_ group: SessionGroup, experimental: Bool) throws {
        var ecg = ECGAnalyzer.parseECG(group.ecgURL)
        var hr = ECGAnalyzer.parseHR(group.hrURL)
        var rr = ECGAnalyzer.parseHRV(group.hrvURL)
        let warnings = try ECGAnalyzer.validateDataIntegrity(ecg: &ecg, hr: &hr, hrv: &rr)
        samples = ecg
        filtered = RecordedECGFilter.values(ecg)
        events = ECGAnalyzer.eventTimestamps(group: group)
        let view = ECGRecordingViewport(samples: ecg, events: events, isEventClip: group.isEventClip)
        // A clip has an exclusive end from its mark. A recording only has
        // the time of its final sample, so include its sampling period.
        let end = ecg.last.map { $0.timestamp < view.end ? view.end : ReportECGTiming.end(after: $0.timestamp) } ?? view.end
        review = ECGReview(ecg: ecg, hr: hr, rr: rr, range: view.origin..<end, experimental: experimental)
        summary = ECGAnalyzer.analyze(ecgData: ecg, hrData: hr, warnings: warnings)
    }
}

struct SessionDetailView: View {
    @Environment(\.appLocalization) private var l
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("protectRecords") private var protected = false
    let group: SessionGroup
    @State private var recording: ReviewedRecording?
    @State private var failure: String?
    @State private var showReport = false
    @State private var editing: MarkReference?
    @State private var notes: [UInt64: SymptomNote] = [:]
    @State private var measurement: ECGMeasurement?
    @AppStorage("experimentalIntervals") private var experimental = false

    var body: some View {
        Group {
            if let recording {
                RecordedECGView(
                    samples: recording.samples, filtered: recording.filtered,
                    events: recording.events, isEventClip: group.isEventClip,
                    notes: notes, review: recording.review, experimental: experimental,
                    editNote: { editing = MarkReference(id: $0) },
                    displayName: group.displayName(in: l),
                    createReport: { measurement = $0; showReport = true }
                ) {
                    if !recording.summary.warnings.isEmpty {
                        Section(l.text("Recording notes")) {
                            ForEach(recording.summary.warnings, id: \.self) { warning in
                                Label(warning, systemImage: "exclamationmark.triangle")
                                    .font(.subheadline)
                            }
                        }
                    }
                    summary(recording)
                }
            } else if let failure {
                ContentUnavailableView(l.text("ECG unavailable"), systemImage: "waveform.slash", description: Text(failure))
            } else {
                ProgressView(l.text("Opening recording…"))
            }
        }
        .navigationTitle(l.text("Recorded ECG"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: phase) { _, value in
            if protected && value == .background { showReport = false; editing = nil; dismiss() }
        }
        .task {
            do {
                let item = group
                let enabled = experimental
                let result = try await Task.detached(priority: .userInitiated) { try ReviewedRecording(item, experimental: enabled) }.value
                guard !Task.isCancelled else { return }
                recording = result
                refreshNotes()
            } catch { failure = error.localizedDescription }
        }
        .sheet(isPresented: $showReport) { ReportSheet(initialGroup: group, measurement: measurement) }
        .sheet(item: $editing) { mark in SymptomNoteEditor(mark: mark, didSave: refreshNotes) }
    }

    private func refreshNotes() {
        for time in recording?.events ?? [] {
            let note = try? PersonalRecords.shared.note(for: time)
            notes[time] = note == SymptomNote() ? nil : note
        }
    }

    private func summary(_ item: ReviewedRecording) -> some View {
        Section(l.text("Recording summary")) {
            LabeledContent(l.text("ECG samples"), value: item.samples.count.formatted())
            LabeledContent(l.text("Samples flagged by the app"),
                           value: String(format: l.text("%.1f%%"), locale: l.locale, item.summary.artifactPercent))
            LabeledContent(l.text("Average HR reading"), value: bpm(item.summary.avgHRBpm))
            if !group.isEventClip {
                LabeledContent(l.text("Minimum sensor HR"), value: bpm(item.summary.minHRBpm))
                LabeledContent(l.text("Maximum sensor HR"), value: bpm(item.summary.maxHRBpm))
            }
            Text(l.text("HR statistics describe sensor readings in this file, not ECG-derived beats. The average is across available readings. Sample flags do not detect every movement artifact; 0% flags does not guarantee a reliable ECG."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func bpm(_ value: Double) -> String {
        value > 0 ? String(format: l.text("%.0f bpm"), locale: l.locale, value) : "—"
    }
}
