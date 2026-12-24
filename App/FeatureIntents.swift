import Foundation

/// Shared between the app and the AlfredWidgets extension, like ButlerTalk.
enum AlfredPilotEntry {
    @MainActor static var action: (() -> Void)?
}

enum AlfredBriefingEntry {
    @MainActor static var action: (() -> Void)?
}

#if !targetEnvironment(macCatalyst)
import AppIntents

/// Runs in the app, which iOS opens first. A locked iPhone may ask for Face ID or the passcode first.
struct AlfredPilotControlIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Pilot"
    static var openAppWhenRun = true
    static var isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult {
        AlfredPilotEntry.action?()
        return .result()
    }
}

struct AlfredBriefingControlIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Briefing"
    static var openAppWhenRun = true
    static var isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult {
        AlfredBriefingEntry.action?()
        return .result()
    }
}
#endif
