import Foundation

struct AgendaEvent: Equatable {
    let title: String
    let start: Date
    let isAllDay: Bool
}

struct AgendaReminder: Equatable {
    let title: String
    let due: Date?
}

enum AgendaBrief {
    /// The owner's tea greeting, said when "Alfred" wakes the assistant. Defined only here.
    static let teaGreeting = "How about some tea then, master? We will talk of the soon activities that must be done."
    static let emptyDay = "Your day is clear, master."
    static let noAccess = "I can't see your calendar yet, master. Please allow access in Settings."

    private static let onesWords = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty",
        "twenty-one", "twenty-two", "twenty-three", "twenty-four", "twenty-five", "twenty-six", "twenty-seven", "twenty-eight", "twenty-nine"
    ]

    private static func numberWord(_ n: Int) -> String {
        guard n >= 1 && n <= 29 else { return "\(n)" }
        return onesWords[n - 1]
    }

    static func spokenTime(hour: Int, minute: Int) -> String {
        let h12 = hour % 12
        let currentHour12 = h12 == 0 ? 12 : h12
        let nextHour12 = h12 + 1  // 1...12

        switch minute {
        case 0:
            let word = numberWord(currentHour12)
            return "\(word) o'clock"
        case 15:
            let word = numberWord(currentHour12)
            return "a quarter past \(word)"
        case 30:
            let word = numberWord(currentHour12)
            return "half past \(word)"
        case 45:
            let word = numberWord(nextHour12)
            return "a quarter to \(word)"
        case 1...29:
            let word = numberWord(currentHour12)
            if minute % 5 == 0 {
                return "\(numberWord(minute)) past \(word)"
            } else if minute == 1 {
                return "one minute past \(word)"
            } else {
                return "\(numberWord(minute)) minutes past \(word)"
            }
        case 31...59:
            let rem = 60 - minute
            let word = numberWord(nextHour12)
            if rem % 5 == 0 {
                return "\(numberWord(rem)) to \(word)"
            } else if rem == 1 {
                return "one minute to \(word)"
            } else {
                return "\(numberWord(rem)) minutes to \(word)"
            }
        default:
            let word = numberWord(currentHour12)
            return "\(word) o'clock"
        }
    }

    private static func cleanTitle(_ rawTitle: String, fallback: String) -> String {
        var t = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasSuffix(".") || t.hasSuffix("!") || t.hasSuffix("?") {
            t.removeLast()
            t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return t.isEmpty ? fallback : t
    }

    static func compose(events: [AgendaEvent], reminders: [AgendaReminder], now: Date, calendar: Calendar) -> String {
        let twentyFourHoursLater = now.addingTimeInterval(24 * 3600)
        let nowDay = calendar.startOfDay(for: now)
        let endOfNowDay = calendar.date(byAdding: .day, value: 1, to: nowDay)?.addingTimeInterval(-1) ?? now

        let filteredEvents = events.filter { event in
            if event.isAllDay {
                return event.start > now && event.start <= twentyFourHoursLater
            } else {
                return event.start >= now && event.start <= twentyFourHoursLater
            }
        }.sorted {
            if $0.start != $1.start {
                return $0.start < $1.start
            }
            return $0.title < $1.title
        }.prefix(3)

        let filteredReminders = reminders.filter { reminder in
            guard let due = reminder.due else { return false }
            return due <= endOfNowDay
        }.sorted {
            let d1 = $0.due ?? Date.distantFuture
            let d2 = $1.due ?? Date.distantFuture
            if d1 != d2 {
                return d1 < d2
            }
            return $0.title < $1.title
        }.prefix(3)

        if filteredEvents.isEmpty && filteredReminders.isEmpty {
            return emptyDay
        }

        var sentences: [String] = []

        for event in filteredEvents {
            let title = cleanTitle(event.title, fallback: "an appointment")
            if event.isAllDay {
                sentences.append("Tomorrow, \(title).")
            } else {
                let eventDay = calendar.startOfDay(for: event.start)
                let hour = calendar.component(.hour, from: event.start)
                let minute = calendar.component(.minute, from: event.start)
                let timeStr = spokenTime(hour: hour, minute: minute)

                if eventDay == nowDay {
                    sentences.append("At \(timeStr), \(title).")
                } else {
                    sentences.append("Tomorrow at \(timeStr), \(title).")
                }
            }
        }

        if !filteredReminders.isEmpty {
            let titles = filteredReminders.map { cleanTitle($0.title, fallback: "something to do") }
            let reminderPhrase: String
            let hasEvents = !filteredEvents.isEmpty

            if titles.count == 1 {
                let t = titles[0]
                reminderPhrase = hasEvents ? "And a reminder: \(t)." : "A reminder: \(t)."
            } else if titles.count == 2 {
                let a = titles[0]
                let b = titles[1]
                reminderPhrase = hasEvents ? "And reminders: \(a) and \(b)." : "Reminders: \(a) and \(b)."
            } else {
                let a = titles[0]
                let b = titles[1]
                let c = titles[2]
                reminderPhrase = hasEvents ? "And reminders: \(a), \(b), and \(c)." : "Reminders: \(a), \(b), and \(c)."
            }
            sentences.append(reminderPhrase)
        }

        return sentences.joined(separator: " ")
    }
}
