import SwiftUI
import WidgetKit

@main
struct AlfredWidgetBundle: WidgetBundle {
    var body: some Widget {
        AskAlfredWidget()
        #if !targetEnvironment(macCatalyst)
        TimerLiveActivity()
        FloatingButlerLiveActivity()
        #endif
    }
}
