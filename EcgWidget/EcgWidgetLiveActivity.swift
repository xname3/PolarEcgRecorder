import ActivityKit
import WidgetKit
import SwiftUI

struct EcgWidgetLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: EcgActivityAttributes.self) { context in
            let display = ActivityDisplay(context)
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.title2)
                        .foregroundStyle(display.ready ? Color.mint : Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(display.localization.text("ECG Event Recorder")).font(.headline)
                        Text(display.status).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text(display.heartRate)
                        .font(.title3.bold().monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .layoutPriority(1)
                }
                EventButton(display: display)
            }
            .padding()
            .foregroundStyle(.white)
            .activityBackgroundTint(.black.opacity(0.92))
            .activitySystemActionForegroundColor(.mint)
        } dynamicIsland: { context in
            let display = ActivityDisplay(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(display.heartRate, systemImage: "heart.fill")
                        .monospacedDigit().foregroundStyle(.mint)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(display.status).font(.caption).multilineTextAlignment(.trailing)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    EventButton(display: display)
                }
            } compactLeading: {
                Image(systemName: display.symbol).foregroundStyle(display.tint)
            } compactTrailing: {
                Text(display.compactRate).monospacedDigit()
            } minimal: {
                Image(systemName: display.symbol).foregroundStyle(display.tint)
            }
        }
    }

    private struct EventButton: View {
        let display: ActivityDisplay

        var body: some View {
            Button(intent: MarkEventIntent()) {
                Label(display.label, systemImage: "flag.fill")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 40)
                    .foregroundStyle(display.ready ? Color.black : Color.secondary)
                    .background(display.ready ? Color.mint : Color.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!display.ready)
        }
    }
}

private struct ActivityDisplay {
    let localization: AppLocalization
    let ready: Bool
    let status: String
    let capturing: Bool
    let rate: Int?

    init(_ context: ActivityViewContext<EcgActivityAttributes>) {
        let language = AppLocalization(language: context.state.languageCode)
        localization = language
        ready = !context.isStale && context.state.canMarkEvent
        capturing = ready && context.state.isEventRecording
        status = context.isStale
            ? language.text("Update delayed · open app")
            : context.state.recordingStatus
        rate = !context.isStale && context.state.currentHR > 0 ? context.state.currentHR : nil
    }

    var symbol: String { ready ? (capturing ? "flag.fill" : "waveform.path.ecg") : "waveform.slash" }
    var tint: Color { ready ? (capturing ? .orange : .mint) : .secondary }
    var compactRate: String { rate.map(String.init) ?? "—" }
    var heartRate: String { rate.map { localization.text("\($0) bpm") } ?? localization.text("HR —") }
    var label: String { capturing ? localization.text("Mark another event") : localization.text("Mark Event") }
}
