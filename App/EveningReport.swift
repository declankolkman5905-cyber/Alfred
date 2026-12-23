import Foundation

/// "Give me my evening report": what Alfred did today, then what tomorrow holds. No AI is asked.
/// The action log holds only fixed names and times, so no message, name or title can be read out of it.
enum EveningReport {
    /// Things done for the owner, in the order he hears them. What was only read or looked up isn't worth telling.
    private static let deeds: [(tool: String, one: String, many: String)] = [
        ("call", "a call", "calls"), ("send_message", "a text message", "text messages"), ("send_email", "an email", "emails"),
        ("create_event", "a calendar event", "calendar events"), ("change_event", "a changed event", "changed events"), ("delete_event", "a deleted event", "deleted events"),
        ("create_reminder", "a new reminder", "new reminders"), ("complete_reminder", "a finished reminder", "finished reminders"),
        ("set_alarm", "an alarm", "alarms"), ("set_timer", "a timer", "timers"), ("save_note", "a note", "notes"), ("remember", "a memory", "memories"),
        ("directions", "a route", "routes"), ("play_music", "a music request", "music requests"), ("start_pilot", "a pilot run", "pilot runs"),
        ("deep_research", "a piece of research", "pieces of research")
    ]

    static func today(_ log: [ActionLogEntry], now: Date = Date(), calendar: Calendar = .current) -> String {
        let entries = log.filter { calendar.isDate($0.time, inSameDayAs: now) && $0.time <= now }
        func tally(_ outcome: ActionOutcome) -> [String] {
            deeds.compactMap { deed in
                let n = entries.filter { $0.tool == deed.tool && $0.outcome == outcome }.count
                return n == 0 ? nil : n == 1 ? deed.one : "\(n) \(deed.many)"
            }
        }
        let done = tally(.done), opened = tally(.opened)
        if done.isEmpty && opened.isEmpty { return "A quiet day, master. My log shows nothing done for you today." }
        var lines: [String] = []
        if !done.isEmpty { lines.append("Today I saw to \(list(done)), master.") }
        // The last step was the owner's, and the log can't tell whether it was taken.
        if !opened.isEmpty { lines.append("I \(done.isEmpty ? "" : "also ")opened \(list(opened)) for you to finish\(done.isEmpty ? ", master" : "").") }
        return lines.joined(separator: " ")
    }

    static func list(_ parts: [String]) -> String {
        parts.count < 2 ? parts.joined() : parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
    }
}
