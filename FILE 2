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
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = NotificationHandler.shared
        UIDevice.current.isBatteryMonitoringEnabled = true
        Assistant.shared.boot()
        return true
    }
}

/// Handles taps on Jarvis notifications (open a link, run the morning briefing, etc.).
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
    static var title: LocalizedStringResource = "Talk to Jarvis"
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Assistant.shared.listenNow()
        return .result()
    }
}

struct AskJarvisIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask Jarvis"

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
                    shortTitle: "Talk to Jarvis",
                    systemImageName: "waveform.circle")
        AppShortcut(intent: AskJarvisIntent(),
                    phrases: ["Ask \(.applicationName)"],
                    shortTitle: "Ask Jarvis",
                    systemImageName: "text.bubble")
    }
}
