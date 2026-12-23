import SwiftUI
import WidgetKit
#if !targetEnvironment(macCatalyst)
import ActivityKit
import AppIntents

// Adapted from Stardive by Daniel Ou (https://github.com/DanielOu1208/stardive), Apache License 2.0:
//   Widgets/StardiveLiveActivity.swift
// Changes for Alfred: the floating butler's phases and colors, a "hint" line in place of the
// "heard" line, a Stop-only button (no countdown or Cancel), and Alfred's names.
// See docs/STARDIVE_COMPARISON.md and THIRD_PARTY_NOTICES.md.

/// The small window with the butler on the Lock Screen and in the Dynamic Island.
struct FloatingButlerLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FloatingButlerActivityAttributes.self) { context in
            ButlerCard(state: context.state)
                .padding(16)
                .activityBackgroundTint(.black.opacity(0.85))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ButlerPhaseIcon(phase: context.state.phase)
                        .font(.title2)
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.label)
                        .font(.headline)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    StopButton()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.state.hint.isEmpty ? "I am here when you need me." : context.state.hint)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                }
            } compactLeading: {
                ButlerPhaseIcon(phase: context.state.phase)
            } compactTrailing: {
                Text(context.state.label)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: 92)
            } minimal: {
                ButlerPhaseIcon(phase: context.state.phase)
            }
            .keylineTint(phaseTint(for: context.state.phase))
        }
    }
}

private func phaseTint(for phase: FloatingButlerActivityAttributes.Phase) -> Color {
    switch phase {
    case .idle: .gray
    case .listening: .cyan
    case .thinking: .indigo
    case .guiding: .blue
    case .done: .green
    case .error: .red
    }
}

private struct ButlerPhaseIcon: View {
    let phase: FloatingButlerActivityAttributes.Phase

    var body: some View {
        Image(systemName: phase.symbol)
            .foregroundStyle(phaseTint(for: phase))
            .contentTransition(.symbolEffect(.replace))
    }
}

/// Stop closes the floating butler window. Alfred stays where it is.
private struct StopButton: View {
    var body: some View {
        Button(intent: StopFloatingButlerIntent()) {
            Label("Stop", systemImage: "stop.fill")
                .font(.caption.weight(.semibold))
        }
        .tint(.red)
    }
}

private struct ButlerCard: View {
    let state: FloatingButlerActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 12) {
            ButlerPhaseIcon(phase: state.phase)
                .font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.label)
                    .font(.headline)
                    .foregroundStyle(.white)
                if !state.hint.isEmpty {
                    Text(state.hint)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(2)
                }
            }
            Spacer()
            StopButton()
        }
    }
}
#endif
