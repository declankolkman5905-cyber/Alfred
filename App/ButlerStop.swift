/// The Lock Screen's Stop button. Shared by the app and the AlfredWidgets extension; the app fills in the work.
enum ButlerStop {
    @MainActor static var action: (() -> Void)?
}

#if !targetEnvironment(macCatalyst)
import AppIntents

/// A LiveActivityIntent runs in the app's process. Stopping only ever does less, so it works while locked.
struct ButlerStopIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop Alfred"
    static var isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor func perform() async throws -> some IntentResult {
        ButlerStop.action?()
        return .result()
    }
}
#endif
