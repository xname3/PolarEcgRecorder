import SwiftUI

struct RecordingControls: View {
    @Environment(\.appLocalization) private var language
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject private var manager = PolarManager.shared
    @Binding var minutes: Int?
    @State private var customInput = ""
    @State private var isEditingDuration = false

    private var customMinutes: Int? {
        guard let value = Int(customInput), (1...525_600).contains(value) else { return nil }
        return value
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        VStack(alignment: .leading, spacing: 8) {
            layout {
                if manager.isStreaming {
                    timer
                } else if !manager.isFinishingRecording {
                    durationMenu
                }
                Button {
                    if manager.isStreaming {
                        manager.stopStreaming()
                    } else {
                        manager.startStreaming(duration: minutes.map { Double($0) * 60 })
                    }
                } label: {
                    if manager.isFinishingRecording {
                        Label(language.text("Finishing recording…"), systemImage: "hourglass")
                            .frame(maxWidth: .infinity, minHeight: 34)
                    } else {
                        Label(manager.isStreaming ? language.text("Stop recording") : language.text("Start recording"),
                              systemImage: manager.isStreaming ? "stop.fill" : "record.circle")
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                }
                .buttonStyle(.bordered).tint(manager.isStreaming ? .red : .recorderTint)
                .disabled(manager.isFinishingRecording || (!manager.isStreaming && !manager.hasFreshECG))
                .accessibilityIdentifier("recorder.record")
            }
            if manager.isStreaming {
                Text(manager.isEventRecording
                     ? language.text("Stopping continuous recording leaves the event clip running.")
                     : language.text("Elapsed time includes connection gaps. Saved files are split hourly."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
        .sheet(isPresented: $isEditingDuration) {
            NavigationStack {
                Form {
                    Section {
                        TextField(language.text("Minutes"), text: $customInput)
                            .keyboardType(.numberPad)
                            .accessibilityIdentifier("recorder.customMinutes")
                    } footer: {
                        Text(language.text("Enter a duration between 1 and 525,600 minutes."))
                    }
                }
                .navigationTitle(language.text("Custom duration"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(language.text("Cancel")) { isEditingDuration = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(language.text("Done")) {
                            minutes = customMinutes
                            isEditingDuration = false
                        }.disabled(customMinutes == nil)
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var durationMenu: some View {
        Menu {
            Button(language.text("Until stopped")) { minutes = nil }
            ForEach([5, 15, 30, 60], id: \.self) { preset in
                Button(language.text("\(preset) min")) { minutes = preset }
            }
            Button(language.text("Custom duration")) {
                customInput = minutes.map(String.init) ?? ""
                isEditingDuration = true
            }
        } label: {
            HStack(spacing: 5) {
                Text(minutes.map { language.text("\($0) min") } ?? language.text("Until stopped"))
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }.font(.subheadline.weight(.medium)).frame(minHeight: 44)
        }
        .accessibilityLabel(language.text("Recording duration"))
        .accessibilityValue(minutes.map { language.text("\($0) min") } ?? language.text("Until stopped"))
        .accessibilityIdentifier("recorder.duration")
    }

    private var timer: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let end = manager.recordingEndsAt, let start = manager.recordingStartedAt {
                Text(language.text("Remaining")).font(.caption).foregroundStyle(.secondary)
                Text(timerInterval: start...end, countsDown: true)
                    .monospacedDigit().frame(minWidth: 86, maxWidth: 130, alignment: .leading)
            } else if let start = manager.recordingStartedAt {
                Text(language.text("Elapsed")).font(.caption).foregroundStyle(.secondary)
                Text(start, style: .timer)
                    .monospacedDigit().frame(minWidth: 86, maxWidth: 130, alignment: .leading)
            }
        }
    }
}

struct EventControl: View {
    @Environment(\.appLocalization) private var language
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject private var manager = PolarManager.shared
    var compact = false

    var body: some View {
        if compact {
            button
        } else {
            VStack(spacing: 6) {
                button
                if let end = manager.eventCaptureEndsAt {
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        if timeline.date < end {
                            Text(language.text("Saving event · \(Int(ceil(end.timeIntervalSince(timeline.date)))) sec remaining"))
                                .font(.caption.weight(.semibold)).monospacedDigit()
                        } else { Text(language.text("Finishing event clip…")).font(.caption) }
                    }
                } else if !typeSize.isAccessibilitySize {
                    Text(manager.hasFreshECG ? language.text("Saves up to 30 sec before + 15 sec after")
                         : language.text("Connect and wait for ECG to mark an event"))
                        .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
            .frame(maxWidth: 760).frame(maxWidth: .infinity)
            .background(.regularMaterial)
        }
    }

    private var button: some View {
        Button { manager.markEvent() } label: {
            HStack(spacing: 5) {
                Image(systemName: "flag.fill").accessibilityHidden(true)
                if compact {
                    Text(language.text("Event button"))
                    if let end = manager.eventCaptureEndsAt {
                        TimelineView(.periodic(from: .now, by: 1)) { timeline in
                            let remaining = Int(ceil(end.timeIntervalSince(timeline.date)))
                            if remaining > 0 {
                                Text(language.text("\(remaining) s")).monospacedDigit()
                                    .accessibilityLabel(language.text("Saving event · \(remaining) sec remaining"))
                            } else {
                                ProgressView().controlSize(.small)
                                    .accessibilityLabel(language.text("Finishing event clip…"))
                            }
                        }
                    }
                } else {
                    Text(manager.isEventRecording ? language.text("Mark another event") : language.text("Mark event"))
                }
            }
                .font(compact ? .subheadline.bold() : .headline)
                .frame(maxWidth: .infinity, minHeight: compact ? 34 : 40)
        }
        .buttonStyle(.borderedProminent).tint(.recorderAccent)
        .disabled(!manager.hasFreshECG)
        .accessibilityIdentifier("recorder.markEvent")
        .accessibilityHint(language.text("Saves up to 30 seconds before and 15 seconds after this press."))
    }
}
