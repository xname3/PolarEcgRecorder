import SwiftUI

/// Only the visible dashboard contributes to the landscape wake preference.
struct LandscapeLiveKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let visible = nextValue()
        value = value || visible
    }
}

struct LandscapeMonitor: View {
    @Environment(\.appLocalization) private var l
    @ObservedObject private var manager = PolarManager.shared
    let trace: LiveECGTrace

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 14) {
                if !manager.hasFreshECG {
                    Label(manager.isRecovering ? l.text("Reconnecting · ECG gap") : l.text("Waiting for ECG"),
                          systemImage: "waveform.slash")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("recorder.status")
                } else if manager.sensorContact == false {
                    Label(l.text("No skin contact"), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                } else if trace.snapshot == nil {
                    Label(l.text("Live"), systemImage: "circle.fill")
                        .foregroundStyle(Color.recorderTint)
                        .accessibilityIdentifier("recorder.status")
                    HStack(spacing: 5) {
                        Image(systemName: "heart.fill").foregroundStyle(.red)
                        Text(manager.currentHR > 0 ? "\(manager.currentHR)" : "—")
                            .font(.title3.bold()).accessibilityIdentifier("measurement.heartRate")
                        Text(l.text("bpm")).font(.caption).foregroundStyle(.secondary)
                    }.accessibilityElement(children: .combine)
                }
                if let snapshot = trace.snapshot {
                    resumeButton(snapshot)
                }
                if manager.isStreaming, let start = manager.recordingStartedAt {
                    HStack(spacing: 5) {
                        Image(systemName: "record.circle.fill").foregroundStyle(.red)
                            .accessibilityLabel(l.text("Recording ECG"))
                        Text(start, style: .timer)
                            .frame(width: 88, alignment: .leading)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("ecg.elapsed")
                }
                Spacer(minLength: 0)
                EventControl(compact: true).frame(width: 164)
            }
            .font(.subheadline.weight(.semibold)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.78)
            if let error = manager.recordingError {
                Text(error.text(using: l)).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            LiveECGGraphView(trace: trace, landscape: true)
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .background(Color(.systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ecg.landscapeMonitor")
    }

    private func resumeButton(_ snapshot: ECGSnapshot) -> some View {
        Button { trace.resume() } label: {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let now = trace.window.end(at: ProcessInfo.processInfo.systemUptime) ?? snapshot.end
                let lag = max(0, Int(((now - snapshot.rightEdge) / 1000).rounded()))
                HStack(spacing: 6) {
                    Image(systemName: "pause.circle.fill").foregroundStyle(Color.secondary)
                    if lag > 0 { Text(l.text("−\(lag) s")).foregroundStyle(Color.secondary) }
                    Text(l.text("Back to live"))
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("ecg.resumeLive")
    }
}
