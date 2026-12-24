import SwiftUI
import WidgetKit

@main
struct AlfredWidgetBundle: WidgetBundle {
    var body: some Widget {
        AskAlfredWidget()
        AlfredFeatureWidget()
        #if !targetEnvironment(macCatalyst)
        TimerLiveActivity()
        ButlerLiveActivity()
        if #available(iOS 18.0, *) {
            TalkControl()
            PilotControl()
            BriefingControl()
        }
        #endif
    }
}
