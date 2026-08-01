import ActivityKit
import WidgetKit
import SwiftUI

struct EcgWidgetLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: EcgActivityAttributes.self) { context in
            // Lock Screen UI
            VStack(spacing: 12) {
                HStack {
                    Image(systemName: "waveform.path.ecg")
                        .foregroundColor(.red)
                        .font(.title2)
                    VStack(alignment: .leading) {
                        Text("Polar ECG Recorder")
                            .font(.headline)
                        Text(context.state.isEventRecording ? "Recording event..." : "Monitoring active")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if context.state.currentHR > 0 {
                        VStack(alignment: .trailing) {
                            Text("\(context.state.currentHR) BPM")
                                .font(.title.bold())
                                .foregroundColor(hrZoneColor(context.state.currentHRZone))
                            Text("Zone: \(hrZoneLabel(context.state.currentHRZone))")
                                .font(.caption.bold())
                                .foregroundColor(hrZoneColor(context.state.currentHRZone))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(hrZoneColor(context.state.currentHRZone).opacity(0.2))
                                .cornerRadius(4)
                        }
                    }
                }
                
                Button(intent: MarkEventIntent()) {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text("Mark Event")
                    }
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.orange)
                    .cornerRadius(8)
                }
                .buttonStyle(.plain)
            }
            .padding()
            .activityBackgroundTint(Color.black.opacity(0.8))
            .activitySystemActionForegroundColor(Color.orange)
            
        } dynamicIsland: { context in
            // Dynamic Island layout
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("\(context.state.currentHR) BPM", systemImage: "waveform.path.ecg")
                        .foregroundColor(hrZoneColor(context.state.currentHRZone))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.isEventRecording ? "EVENT" : "Z: \(hrZoneLabel(context.state.currentHRZone))")
                        .foregroundColor(context.state.isEventRecording ? .orange : hrZoneColor(context.state.currentHRZone))
                        .bold()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Button(intent: MarkEventIntent()) {
                        Text("Mark Event")
                            .bold()
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity)
                            .background(Color.orange)
                            .cornerRadius(8)
                    }
                }
            } compactLeading: {
                Image(systemName: "waveform.path.ecg").foregroundColor(.red)
            } compactTrailing: {
                Text("\(context.state.currentHR)")
            } minimal: {
                Image(systemName: "waveform.path.ecg").foregroundColor(.red)
            }
        }
    }
    
    private func hrZoneLabel(_ zone: Int) -> String {
        switch zone {
        case 5: return "Z5"
        case 4: return "Z4"
        case 3: return "Z3"
        case 2: return "Z2"
        case 1: return "Z1"
        default: return "Rest"
        }
    }
    
    private func hrZoneColor(_ zone: Int) -> Color {
        switch zone {
        case 5: return .red
        case 4: return .orange
        case 3: return .green
        case 2: return .blue
        default: return .gray
        }
    }
}
