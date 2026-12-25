import Foundation
import UserNotifications

enum ButlerReminders {
    static let signingNotificationID = "resign"
    private static let warnedDateKey = "alfred.signing.warnedExpiry"
    /// The profile changes only when Alfred is reinstalled, so Settings reads it once.
    static let cachedExpirationDate: Date? = signingExpirationDate()

    static func signingExpirationDate() -> Date? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return parseExpirationDate(from: data)
    }

    static func parseExpirationDate(from data: Data) -> Date? {
        InstallProfile.plist(data)?["ExpirationDate"] as? Date
    }

    static func refreshSigningReminder() async {
        guard let expirationDate = signingExpirationDate(), expirationDate > Date() else {
            Notify.cancel(signingNotificationID)
            return
        }

        let now = Date()
        let triggerDate = expirationDate.addingTimeInterval(-24 * 3600)

        if triggerDate > now {
            await Notify.schedule(
                title: "Alfred needs re-signing",
                body: "Tomorrow my signing runs out, master. Refresh or install me again in SideStore before then, the same way as last time.",
                at: triggerDate,
                id: signingNotificationID
            )
        } else {
            let warnedTimestamp = UserDefaults.standard.double(forKey: warnedDateKey)
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional else { return }   // keep the warning until it can be shown
            if warnedTimestamp != expirationDate.timeIntervalSince1970 {
                UserDefaults.standard.set(expirationDate.timeIntervalSince1970, forKey: warnedDateKey)
                await Notify.schedule(
                    title: "Alfred needs re-signing",
                    body: "Tomorrow my signing runs out, master. Refresh or install me again in SideStore before then, the same way as last time.",
                    at: now.addingTimeInterval(60),
                    id: signingNotificationID
                )
            }
        }
    }
}
