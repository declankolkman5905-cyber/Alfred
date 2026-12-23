/// The "Talk to Alfred" button for the Lock Screen, Control Center and the Action button. Shared by the app and the
/// AlfredWidgets extension; the app fills in the work.
enum ButlerTalk {
    @MainActor static var action: (() -> Void)?
}

#if !targetEnvironment(macCatalyst)
import AppIntents

/// Runs in the app, which iOS opens first. On a locked iPhone iOS asks for Face ID or the passcode before that.
struct ButlerTalkIntent: AppIntent {
    static var title: LocalizedStringResource = "Talk to Alfred"
    static var openAppWhenRun = true
    static var isDiscoverable = false   // Shortcuts already has "Talk to Alfred"

    @MainActor func perform() async throws -> some IntentResult {
        ButlerTalk.action?()
        return .result()
    }
}
#endif
