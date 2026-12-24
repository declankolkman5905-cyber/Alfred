import SwiftUI
import UserNotifications
import AppIntents

@main
struct JarvisApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
                .modifier(FeatureLinkHost())
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = NotificationHandler.shared
        UIDevice.current.isBatteryMonitoringEnabled = true
        _ = SharedScreen.launched
        Assistant.shared.boot()
        FloatingLink.start()
        ButlerTalk.action = { Assistant.shared.faceTap() }
        AlfredPilotEntry.action = { Assistant.shared.openPilotFromLockScreen() }
        AlfredBriefingEntry.action = { Assistant.shared.deliverLockScreenBriefing() }
        UltronHost.shared.start()
        CrashReports.shared.start()
        Task { @MainActor in ArrivalBriefManager.shared.setup() }
        return true
    }
}

/// Handles taps on Alfred notifications (open a link, run the morning briefing, etc.).
final class NotificationHandler: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationHandler()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        var info: [String: String] = [:]
        for (k, v) in response.notification.request.content.userInfo {
            if let key = k as? String, let value = v as? String { info[key] = value }
        }
        let payload = info
        DispatchQueue.main.async {
            Task { @MainActor in Assistant.shared.handleNotification(payload) }
            completionHandler()
        }
    }
}

// MARK: - Siri, Shortcuts, Action button and Vocal Shortcuts

struct TalkToJarvisIntent: AppIntent {
    static var title: LocalizedStringResource = "Talk to Alfred"
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Assistant.shared.listenNow()
        return .result()
    }
}

struct AskJarvisIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask Alfred"

    @Parameter(title: "Request")
    var request: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let reply = await Assistant.shared.answer(request, speak: false)
        return .result(value: reply, dialog: "\(reply)")
    }
}

struct JarvisShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TalkToJarvisIntent(),
                    phrases: ["Talk to \(.applicationName)", "Wake up \(.applicationName)"],
                    shortTitle: "Talk to Alfred",
                    systemImageName: "waveform.circle")
        AppShortcut(intent: AskJarvisIntent(),
                    phrases: ["Ask \(.applicationName)"],
                    shortTitle: "Ask Alfred",
                    systemImageName: "text.bubble")
        AppShortcut(intent: FindCheckmateIntent(),
                    phrases: ["Find checkmate with \(.applicationName)",
                              "Find mate with \(.applicationName)",
                              "Solve this chess position with \(.applicationName)"],
                    shortTitle: "Find Checkmate",
                    systemImageName: "checkerboard.rectangle")
    }
}
