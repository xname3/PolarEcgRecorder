import SwiftUI

struct SourceFilePicker: View {
    @Environment(\.appLocalization) private var l
    @Environment(\.dismiss) private var dismiss
    let recordings: [SavedRecording]
    @State private var selected = Set<URL>()
    @State private var sharing: TemporaryShareFile?
    @State private var task: Task<Void, Never>?
    @State private var failure: String?

    private var files: [SourceFile] {
        recordings.flatMap { $0.parts.flatMap(SourceFile.files) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(l.text("Original CSV files contain all recorded rows, including flags and event markers. Filters and report settings have no effect. File names use UTC."))
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button(l.text("Select ECG across all recordings")) {
                            selected = Set(files.filter { $0.kind == .ecg }.map(\.url))
                        }
                        if !selected.isEmpty {
                            Spacer()
                            Button(l.text("Clear")) { selected.removeAll() }
                        }
                    }.buttonStyle(.borderless)
                }
                ForEach(recordings) { recording in
                    ForEach(recording.parts) { part in
                        let items = SourceFile.files(part)
                        Section {
                            ForEach(items) { file in
                                Button {
                                    if !selected.insert(file.url).inserted { selected.remove(file.url) }
                                } label: {
                                    HStack {
                                        Image(systemName: selected.contains(file.url) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(selected.contains(file.url) ? Color.accentColor : Color.secondary)
                                        VStack(alignment: .leading) {
                                            Text(file.kind.title(l)).foregroundStyle(.primary)
                                            Text(file.name).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selected.contains(file.url) ? .isSelected : [])
                            }
                        } header: {
                            let urls = Set(items.map(\.url))
                            let all = urls.isSubset(of: selected)
                            HStack {
                                Text(part.displayName(in: l)).fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button(all ? l.text("Clear") : l.text("Select all")) {
                                    if all { selected.subtract(urls) } else { selected.formUnion(urls) }
                                }.frame(minHeight: 44)
                            }.textCase(nil)
                        }
                    }
                }
            }
            .navigationTitle(l.text("Export originals"))
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                Button(action: share) {
                    HStack {
                        if task != nil { ProgressView() }
                        Label(selected.count > 1 ? l.text("Share ZIP") : l.text("Share CSV"), systemImage: "square.and.arrow.up")
                        Text(verbatim: "(\(selected.count))")
                    }.frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(selected.isEmpty).padding().background(.bar)
            }
            .disabled(task != nil)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l.text("Cancel")) { task?.cancel(); dismiss() }
                }
            }
        }
        .onDisappear { task?.cancel() }
        .sheet(item: $sharing) { file in TemporaryShare(file: file) }
        .alert(l.text("Export failed"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button(l.text("OK")) { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private func share() {
        let selection = files.filter { selected.contains($0.url) }
        task = Task {
            defer { task = nil }
            do {
                let file = TemporaryShareFile(url: try await SourceFile.export(selection))
                try Task.checkCancellation()
                sharing = file
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
