import SwiftUI

struct ReportComposerView: View {
    @Environment(\.appLocalization) private var l
    @Environment(\.dismiss) private var dismiss
    @AppStorage("reportAveragingSeconds") private var averageSeconds = 30
    @State private var catalog: ReportCatalog?
    @State private var scope: ReportScope
    @State private var now = Date()
    @State private var from = Date()
    @State private var through = Date()
    @State private var chosenMarks = Set<UInt64>()
    @State private var fields = Set<String>()
    @State private var chosenNotes = Set<UInt64>()
    @State private var includeRecordings = true
    @State private var trace: ReportTrace = .original
    @State private var incomplete: ReportExporter.Package?
    @State private var csv = false
    @State private var analysis = false
    @State private var includeContext = false
    @State private var rrGraph = false
    @State private var detail = false
    @State private var includeMeasurement = false
    @State private var edf = false
    @State private var ishne = false
    @State private var export: Task<Void, Never>?
    @State private var sharing: TemporaryShareFile?
    @State private var failure: String?

    private let initialGroup: SessionGroup?
    private let profile: [String: String]
    private let notes: [UInt64: SymptomNote]
    private let measurement: ECGMeasurement?

    init(initialGroup: SessionGroup? = nil, profile: [String: String] = [:], notes: [UInt64: SymptomNote] = [:],
         measurement: ECGMeasurement? = nil,
         catalog: ReportCatalog? = nil) {
        _catalog = State(initialValue: catalog)
        self.initialGroup = initialGroup
        self.profile = profile.filter { !$0.value.isEmpty }
        self.notes = notes
        self.measurement = measurement
        _scope = State(initialValue: initialGroup == nil ? .today : .recording)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let catalog {
                    let selection = selected(in: catalog)
                    Form {
                        scopeSection(catalog, selection)
                        if !selection.roots.isEmpty {
                            Section(l.text("Mean heart rate")) {
                                Stepper(value: $averageSeconds, in: 15...60) {
                                    LabeledContent(l.text("Averaging window"), value: "\(averageSeconds) s")
                                }
                                Text(l.text("Each selected continuous recording can contribute its slowest and fastest one-minute ECG excerpts."))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Section {
                            Picker(l.text("PDF trace"), selection: $trace) {
                                ForEach(ReportTrace.allCases, id: \.self) { mode in
                                    Text(mode.title(l)).tag(mode)
                                }
                            }.pickerStyle(.inline)
                            if !selection.marks.isEmpty {
                                Toggle(l.text("Enlarged event strips · 50 mm/s"), isOn: $detail)
                            }
                            Toggle(l.text("RR chart"), isOn: $rrGraph)
                            if let measurement, scope == .recording, measurement.duration > 60_000 {
                                Text(l.text("PDF measurements are limited to 60 seconds.")).font(.footnote)
                            }
                            if let measurement, scope == .recording, measurement.duration <= 60_000 {
                                Toggle(l.text("My measurement") + " · " + measurement.label(l), isOn: $includeMeasurement)
                                Text(l.text("Adds the measured ECG span with up to two seconds on each side. Voltages are RAW."))
                                    .font(.footnote)
                            }
                        } footer: {
                            Text(l.text("RAW preserves sensor values. Stabilization is applied to the PDF only."))
                        }
                        privateFields(selection)
                        attachments(selection)
                    }
                    .safeAreaInset(edge: .bottom) {
                        Button { share(catalog, selection) } label: {
                            Label(csv || edf || ishne || analysis || shareContext(selection) ? l.text("Share ZIP") : l.text("Share PDF"),
                                  systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(selection.isEmpty)
                        .padding()
                        .background(.regularMaterial)
                    }
                    .disabled(export != nil)
                    .overlay {
                        if export != nil {
                            ProgressView(l.text("Preparing report…"))
                                .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(l.text("Create report"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l.text("Cancel")) { export?.cancel(); dismiss() }
                }
            }
        }
        .task {
            guard catalog == nil else { return }
            now = Date()
            from = now
            through = now
            catalog = await Task.detached {
                ReportCatalog(groups: StorageManager.shared.getGroupedSessions())
            }.value
        }
        .sheet(item: $sharing) { file in TemporaryShare(file: file) }
        .onDisappear {
            export?.cancel()
            discardPending()
        }
        .alert(l.text("Some files could not be included"), isPresented: Binding(
            get: { incomplete != nil }, set: { _ in }
        ), presenting: incomplete) { package in
            Button(l.text("Share available files")) {
                incomplete = nil
                sharing = TemporaryShareFile(url: package.url)
            }
            Button(l.text("Cancel"), role: .cancel) { discardPending() }
        } message: { package in
            Text(package.omitted.prefix(3).joined(separator: "\n") + "\n" + l.text("The ZIP lists all omitted files."))
        }
        .alert(l.text("Export failed"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button(l.text("OK")) { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private func discardPending() {
        if let incomplete {
            try? FileManager.default.removeItem(at: incomplete.url.deletingLastPathComponent())
            self.incomplete = nil
        }
    }

    private func selected(in catalog: ReportCatalog) -> ReportSelection {
        if scope == .recording, let group = initialGroup { return catalog.selection(group: group) }
        if scope == .events { return ReportSelection(marks: chosenMarks.sorted()) }
        let period = scope.interval(now: now, from: from, through: through)
        return catalog.selection(period: period, includingRecordings: includeRecordings)
    }

    private func date(_ mark: UInt64) -> String {
        Date(timeIntervalSince1970: Double(mark) / 1000)
            .formatted(.dateTime.year().month().day().hour().minute().second().secondFraction(.fractional(3)).locale(l.locale))
    }

    private func scopeSection(_ catalog: ReportCatalog, _ selection: ReportSelection) -> some View {
        Section {
            Picker(l.text("Include"), selection: $scope) {
                if let group = initialGroup {
                    Text(group.isEventClip ? l.text("This event clip") : l.text("This recording")).tag(ReportScope.recording)
                }
                Text(l.text("Today")).tag(ReportScope.today)
                Text(l.text("Last 24 hours")).tag(ReportScope.lastDay)
                Text(l.text("Last 7 days")).tag(ReportScope.week)
                Text(l.text("Last 30 days")).tag(ReportScope.month)
                Text(l.text("Custom dates")).tag(ReportScope.custom)
                Text(l.text("Choose events")).tag(ReportScope.events)
            }
            if scope == .custom {
                DatePicker(l.text("From"), selection: $from, in: ...through, displayedComponents: .date)
                DatePicker(l.text("Through"), selection: $through, in: min(from, now)...now, displayedComponents: .date)
            }
            if scope == .events {
                ForEach(catalog.marks.reversed(), id: \.self) { mark in
                    Toggle(date(mark), isOn: toggle(mark, in: $chosenMarks))
                }
            } else if scope != .recording {
                Toggle(l.text("Include continuous recordings"), isOn: $includeRecordings)
            }
            LabeledContent(l.text("Button presses"), value: String(selection.marks.count))
            if !selection.roots.isEmpty {
                LabeledContent(l.text("Continuous recordings"), value: String(selection.roots.count))
            }
            if selection.isEmpty { Text(l.text("Nothing selected for this period.")).foregroundStyle(.secondary) }
        } footer: {
            Text(l.text("Selected events include up to 30 seconds before and 15 seconds after each press, even across a date boundary."))
        }
    }

    private func toggle<T: Hashable>(_ item: T, in values: Binding<Set<T>>) -> Binding<Bool> {
        Binding(get: { values.wrappedValue.contains(item) }, set: { show in
            if show { values.wrappedValue.insert(item) }
            else { values.wrappedValue.remove(item) }
        })
    }

    @ViewBuilder private func privateFields(_ selection: ReportSelection) -> some View {
        let options = selection.marks.filter { notes[$0] != nil }
        if !profile.isEmpty || !options.isEmpty {
            Section {
                ForEach(profile.keys.sorted(), id: \.self) { key in
                    Toggle(isOn: toggle(key, in: $fields)) {
                        Text(key)
                        Text(profile[key] ?? "").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                ForEach(options, id: \.self) { mark in
                    Toggle(isOn: toggle(mark, in: $chosenNotes)) {
                        Text(date(mark))
                        Text(notes[mark]?.description(l) ?? "").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(l.text("Optional PDF details"))
            } footer: {
                Text(l.text("Only enabled fields and notes will be shared. Dates and free text may identify you."))
            }
        }
    }

    private func shareContext(_ selection: ReportSelection) -> Bool {
        includeContext && selection.marks.contains { chosenNotes.contains($0) && notes[$0] != nil }
    }

    private func attachments(_ selection: ReportSelection) -> some View {
        Section {
            Toggle(l.text("Raw ECG, heart rate and RR · CSV"), isOn: $csv)
            Toggle(l.text("Signal quality, peaks and RR timing · experimental"), isOn: $analysis)
            if analysis {
                Text(l.text("Includes estimated times, uncertain matches and intervals to review. No diagnosis.")).font(.footnote)
            }
            if selection.marks.contains(where: { chosenNotes.contains($0) }) {
                Toggle(l.text("Selected notes including free text · JSON"), isOn: $includeContext)
            }
            Toggle("EDF+", isOn: $edf)
            Toggle("ISHNE Holter", isOn: $ishne)
            if edf {
                Text(l.text("EDF+ contains placeholders. Exclude samples with status 0 or 2 from analysis."))
                    .font(.footnote)
            }
            if ishne {
                Text(l.text("ISHNE uses nominal 130 Hz and whole seconds. Use CSV for exact sample and event times."))
                    .font(.footnote)
            }
        } header: {
            Text(l.text("Additional files"))
        } footer: {
            Text(l.text("The ZIP contains only report excerpts. For complete CSV files, choose Export originals in Recordings."))
        }
    }

    private func share(_ catalog: ReportCatalog, _ selection: ReportSelection) {
        let include = includeMeasurement && scope == .recording && (measurement?.duration ?? .max) <= 60_000
        let request = ReportRequest(catalog: catalog, selection: selection, averageSeconds: averageSeconds,
                                    profile: profile.filter { fields.contains($0.key) },
                                    notes: notes.filter { chosenNotes.contains($0.key) && selection.marks.contains($0.key) },
                                    csv: csv, edf: edf, ishne: ishne, localization: l, trace: trace,
                                    analysis: analysis, includeContext: shareContext(selection), rrGraph: rrGraph,
                                    detail: detail, measurement: include ? measurement : nil,
                                    measurementRoot: include ? initialGroup?.recordingRootKey : nil)
        export = Task(priority: .userInitiated) {
            defer { export = nil }
            do {
                let package = try await ReportExporter.prepare(request)
                let url = package.url
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                } else if !package.omitted.isEmpty {
                    incomplete = package
                } else {
                    sharing = TemporaryShareFile(url: url)
                }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
