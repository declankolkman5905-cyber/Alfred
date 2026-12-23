import SwiftUI
import WidgetKit
import ActivityKit

#if !targetEnvironment(macCatalyst)

/// Counts down to the end date; shows "Done" once the activity is stale.
private struct Countdown: View {
    let end: Date
    let isStale: Bool
    var body: some View {
        if isStale || end <= Date() {
            Text("Done")
        } else {
            Text(timerInterval: Date()...end, countsDown: true)
                .monospacedDigit()
        }
    }
}

struct TimerLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TimerActivityAttributes.self) { context in
            // This one stands on the Lock Screen, for anyone to read; the label shows in the Dynamic Island.
            HStack {
                Image(systemName: "timer").foregroundStyle(.yellow)
                Text(TimerWords.lockScreen).font(.headline).lineLimit(1)
                Spacer()
                Countdown(end: context.state.endDate, isStale: context.isStale)
                    .font(.title2)
            }
            .padding()
            .activityBackgroundTint(.black.opacity(0.8))
            .activitySystemActionForegroundColor(.white)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(TimerWords.lockScreen)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.label, systemImage: "timer")
                        .font(.caption).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Countdown(end: context.state.endDate, isStale: context.isStale)
                        .font(.headline)
                }
            } compactLeading: {
                Image(systemName: "timer").foregroundStyle(.yellow)
                    .accessibilityLabel("Timer")
            } compactTrailing: {
                Countdown(end: context.state.endDate, isStale: context.isStale)
                    .font(.caption)
                    .frame(maxWidth: 52)
            } minimal: {
                Image(systemName: "timer").foregroundStyle(.yellow)
                    .accessibilityLabel("Timer")
            }
        }
    }
}

#endif
