import Foundation

#if targetEnvironment(macCatalyst)
// The Catalyst type-check SDK gates ActivityKit behind a far newer version than iOS 16.2, so it gets a no-op.
enum LiveTimer {
    @discardableResult static func start(label: String, endDate: Date) -> Bool { false }
    static func endExpired() async {}
    static func end(at date: Date) async {}
}
#else
import ActivityKit

/// Lock Screen and Dynamic Island countdown for the set_timer tool.
/// The timer itself is the notification in Notify.schedule; this is a bonus on top.
/// If Live Activities are off, unavailable, or cannot start (for example when the
/// app is in the background), the timer works exactly as before.
enum LiveTimer {
    /// Live Activities are removed by the system after 8 hours; do not start longer ones.
    static let longestSeconds: TimeInterval = 8 * 3600
    static let longestLabel = 40

    /// One line, trimmed, capped. Falls back to "Timer". The Dynamic Island shows it, the Lock Screen does not.
    static func cleanLabel(_ raw: String) -> String {
        let oneLine = raw.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if oneLine.isEmpty { return "Timer" }
        return String(oneLine.prefix(longestLabel))
    }

    /// Starts the countdown. Returns true if it is on screen. The activity goes stale at the end
    /// date and is ended then while the app is still running; endExpired() clears any it missed.
    @discardableResult
    static func start(label: String, endDate: Date) -> Bool {
        let seconds = endDate.timeIntervalSinceNow
        guard seconds > 0, seconds <= longestSeconds,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        let state = TimerActivityAttributes.ContentState(endDate: endDate)
        let activity: Activity<TimerActivityAttributes>
        do {
            activity = try Activity.request(attributes: TimerActivityAttributes(label: cleanLabel(label)),
                                            content: ActivityContent(state: state, staleDate: endDate),
                                            pushType: nil)
        } catch {
            return false
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0, endDate.timeIntervalSinceNow) * 1_000_000_000))
            await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .immediate)
        }
        return true
    }

    /// Ends the countdown of a cancelled timer.
    static func end(at date: Date) async {
        for activity in Activity<TimerActivityAttributes>.activities
        where abs(activity.content.state.endDate.timeIntervalSince(date)) < 1 {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Ends countdowns whose time has passed (the app may have been suspended at the end date).
    static func endExpired() async {
        for activity in Activity<TimerActivityAttributes>.activities
        where activity.content.state.endDate <= Date() {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
#endif
