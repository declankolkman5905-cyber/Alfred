import Foundation

enum TimerWords {
    /// Instead of the owner's label wherever a locked iPhone can show or say it.
    static let lockScreen = "Timer"
}
#if !targetEnvironment(macCatalyst)
import ActivityKit

// Not compiled for the Mac Catalyst type-check: that SDK gates ActivityKit behind a far newer version than iOS 16.2.
/// Shared by the app and the AlfredWidgets extension (compiled into both targets).
/// The label is short, single-line text; the end date drives the Lock Screen countdown.
struct TimerActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var endDate: Date
    }
    var label: String
}
#endif
