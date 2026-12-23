import SwiftUI
import UIKit
import WidgetKit
import ActivityKit
import AppIntents

#if !targetEnvironment(macCatalyst)

private func words(_ doing: ButlerDoing) -> String { "\(doing.words)" }

private struct ButlerFace: View {
    let size: CGFloat
    var body: some View {
        (UIImage(named: "ButlerFace").map { Image(uiImage: $0) } ?? Image(systemName: "person.fill"))
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityLabel("Alfred")
    }
}

private struct ButlerSymbol: View {
    let doing: ButlerDoing
    var body: some View {
        Image(systemName: "\(doing.symbol)")
            .foregroundStyle(.yellow)
            .accessibilityLabel(words(doing))
    }
}

private struct StopButton: View {
    var body: some View {
        Button(intent: ButlerStopIntent()) {
            Label("Stop", systemImage: "stop.fill")
        }
        .tint(.red)
        .accessibilityLabel("Stop Alfred")
    }
}

struct ButlerLiveActivity: Widget {
    /// Only opens the app: "listen" would cut him off while he speaks.
    private static let url = URL(string: "alfred://open")

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ButlerActivityAttributes.self) { context in
            let doing = context.state.doing.shown(stale: context.isStale)
            HStack(spacing: 12) {
                ButlerFace(size: 44)
                Text(words(doing)).font(.headline).foregroundStyle(.white).lineLimit(2)
                Spacer(minLength: 0)
                StopButton()
            }
            .padding()
            .activityBackgroundTint(.black.opacity(0.8))
            .activitySystemActionForegroundColor(.white)
            .widgetURL(Self.url)
        } dynamicIsland: { context in
            let doing = context.state.doing.shown(stale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ButlerFace(size: 44)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    StopButton()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(words(doing)).font(.headline).lineLimit(2)
                }
            } compactLeading: {
                ButlerFace(size: 22)
            } compactTrailing: {
                ButlerSymbol(doing: doing)
            } minimal: {
                ButlerFace(size: 22)
                    .accessibilityLabel("Alfred, \(words(doing))")
            }
            .widgetURL(Self.url)
        }
    }
}

#endif
