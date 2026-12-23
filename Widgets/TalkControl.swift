#if !targetEnvironment(macCatalyst)
import AppIntents
import SwiftUI
import WidgetKit

/// The owner puts it at the bottom of the Lock Screen, into Control Center or on the Action button.
@available(iOS 18.0, *)
struct TalkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "TalkControl") {
            ControlWidgetButton(action: ButlerTalkIntent()) {
                Label("Talk to Alfred", systemImage: "mustache.fill")
            }
        }
        .displayName("Talk to Alfred")
        .description("Opens Alfred, listening.")
    }
}
#endif
