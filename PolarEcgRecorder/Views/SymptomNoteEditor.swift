import SwiftUI
import Combine

nonisolated struct MarkReference: Identifiable {
    let id: UInt64
    var date: Date { Date(timeIntervalSince1970: Double(id) / 1000) }
}

/// The button always captures first. Presentation waits for the clip to finish
/// and for the app to be active, including when a Live Activity made the mark.
@MainActor
final class EventPrompts: ObservableObject {
    static let shared = EventPrompts()
    private var capturing: [MarkReference] = []
    private var ready: [MarkReference] = []
    private var active = false
    @Published var displayed: MarkReference?

    func accept(_ timestamp: UInt64) {
        if enabled { capturing.append(MarkReference(id: timestamp)) }
    }

    func captureEnded() {
        ready.append(contentsOf: capturing)
        capturing.removeAll()
        next()
    }

    func setActive(_ value: Bool) {
        active = value
        next()
    }

    func next() {
        guard enabled else {
            ready.removeAll()
            capturing.removeAll()
            return
        }
        guard active, displayed == nil, !ready.isEmpty else { return }
        displayed = ready.removeFirst()
    }

    private var enabled: Bool { UserDefaults.standard.object(forKey: "promptSymptoms") as? Bool ?? true }
}

struct SymptomNoteEditor: View {
    @Environment(\.appLocalization) private var l
    @Environment(\.dismiss) private var dismiss
    let mark: MarkReference
    var isPrompt = false
    var didSave: () -> Void = {}
    @State private var note = SymptomNote()
    @State private var loaded = false
    @State private var error: String?
    @AppStorage("promptSymptoms") private var promptSymptoms = true

    private var contextFields: some View {
        Section(l.text("Event context")) {
            Picker(l.text("Position"), selection: $note.position) {
                Text(l.text("Unspecified")).tag(nil as BodyPosition?)
                ForEach(BodyPosition.allCases, id: \.self) { Text($0.label(l)).tag(Optional($0)) }
            }
            Picker(l.text("Activity"), selection: $note.activity) {
                Text(l.text("Unspecified")).tag(nil as EventActivity?)
                ForEach(EventActivity.allCases, id: \.self) { Text($0.label(l)).tag(Optional($0)) }
            }
            Picker(l.text("Intensity"), selection: $note.intensity) {
                Text(l.text("Unspecified")).tag(nil as Int?)
                ForEach(1...5, id: \.self) { Text("\($0)/5").tag(Optional($0)) }
            }
            DisclosureGroup(l.text("Other sensations")) {
                ForEach(Symptom.allCases.filter { $0 != note.symptom }) { symptom in
                    Toggle(symptom.label(l), isOn: Binding(get: { note.accompanying.contains(symptom) }, set: {
                        if $0 { note.accompanying.insert(symptom) } else { note.accompanying.remove(symptom) }
                    }))
                }
            }
        }
        .onChange(of: note.symptom) { _, value in
            if let value { note.accompanying.remove(value) }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(mark.date.formatted(.dateTime.year().month().day().hour().minute().second().locale(l.locale)))
                        .monospacedDigit()
                    Picker(l.text("What did you feel?"), selection: $note.symptom) {
                        Text(l.text("Unspecified")).tag(nil as Symptom?)
                        ForEach(Symptom.allCases) { symptom in
                            Text(symptom.label(l)).tag(Optional(symptom))
                        }
                    }
                    Picker(l.text("Estimated time before press"), selection: $note.secondsBeforePress) {
                        Text(l.text("Unspecified")).tag(nil as Int?)
                        Text(l.text("At the press")).tag(Optional(0))
                        ForEach(1...Int(RecordingPolicy.preEventSeconds), id: \.self) { seconds in
                            Text("\(seconds) s").tag(Optional(seconds))
                        }
                    }
                    TextField(l.text("Notes"), text: $note.text, axis: .vertical)
                        .lineLimit(3...8)
                } footer: {
                    Text(l.text("This describes what you felt at the time. You can edit it later in Recordings."))
                }
                contextFields
                if isPrompt { Toggle(l.text("Ask after saving an event"), isOn: $promptSymptoms) }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(l.text("Event note"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isPrompt ? l.text("Skip") : l.text("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(l.text("Save")) {
                        do {
                            try PersonalRecords.shared.save(note, for: mark.id)
                            didSave()
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }.disabled(!loaded)
                }
            }
            .onAppear {
                guard !loaded else { return }
                do { note = try PersonalRecords.shared.note(for: mark.id); loaded = true }
                catch { self.error = error.localizedDescription }
            }
        }
    }
}
