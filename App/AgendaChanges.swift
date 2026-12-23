import EventKit
import SwiftUI

/// Finishing, moving and deleting the owner's reminders and events.

enum AgendaKind: Equatable { case reminder, event }

struct AgendaAlarm: Equatable {
    var date: Date?
    var offset: TimeInterval = 0
    /// Set for "when I get there" alerts, which would otherwise come back as plain ones.
    var place: AgendaPlace? = nil
}

struct AgendaPlace: Equatable {
    var title: String
    var latitude: Double?
    var longitude: Double?
    var radius: Double
    var proximity: Int
}

/// One reminder or event as read from the iPhone: enough to name it, to notice it changed, and to put it back.
struct AgendaItem: Equatable {
    var kind: AgendaKind
    var id: String
    var title: String
    /// The event's start, or the reminder's due date; nil for a reminder without one.
    var start: Date?
    var end: Date? = nil
    var allDay = false
    var location = ""
    var notes = ""
    var url: URL? = nil
    var priority = 0
    var alarms: [AgendaAlarm] = []
    var calendar = ""
    var calendarID = ""
    var canChange = true
    var repeats = false
    /// Only for putting a deleted series back; not compared, as the objects differ on every read.
    var rules: [EKRecurrenceRule] = []

    static func == (a: AgendaItem, b: AgendaItem) -> Bool {
        a.kind == b.kind && a.id == b.id && a.title == b.title && a.start == b.start && a.end == b.end && a.allDay == b.allDay
            && a.location == b.location && a.notes == b.notes && a.url == b.url && a.priority == b.priority && a.alarms == b.alarms
            && a.calendarID == b.calendarID && a.canChange == b.canChange && a.repeats == b.repeats
    }
}

enum AgendaEdit: Equatable { case complete, delete, change(AgendaItem) }

/// What was there before a change, kept in memory only.
struct AgendaUndo {
    var old: AgendaItem
    var edit: AgendaEdit
    /// Every following occurrence went along.
    var following: Bool
}

/// The one place that receives the records.
@MainActor enum AgendaHistory {
    static var records: [AgendaUndo] = []
    static func keep(_ record: AgendaUndo) { records = Array((records + [record]).suffix(20)) }
}

protocol AgendaStore {
    func allowed(_ kind: AgendaKind) async -> Bool
    /// Open reminders, all of them; events that touch the window.
    func items(_ kind: AgendaKind, from: Date, to: Date) async -> [AgendaItem]
    /// The same one as it is now; nil when it is gone, finished or moved.
    func reread(_ item: AgendaItem) async -> AgendaItem?
    /// Returns a changed event as saved: one occurrence of a series gets a new identifier.
    @discardableResult func apply(_ edit: AgendaEdit, to item: AgendaItem, following: Bool) async throws -> AgendaItem?
    // For "undo that" (Undo.swift).
    func find(_ kind: AgendaKind, id: String) async -> AgendaItem?
    /// The finished reminder as it is now; nil when it is gone or open again.
    func done(_ item: AgendaItem) async -> AgendaItem?
    func reopen(_ item: AgendaItem) async throws
    func restore(_ old: AgendaItem, over current: AgendaItem) async throws
    func create(_ item: AgendaItem) async throws -> AgendaItem
}

struct EventKitAgenda: AgendaStore {
    var store: EKEventStore { CalendarService.store }
    private struct Gone: Error {}

    func allowed(_ kind: AgendaKind) async -> Bool {
        kind == .event ? await CalendarService.eventsOK() : await CalendarService.remindersOK()
    }

    func items(_ kind: AgendaKind, from: Date, to: Date) async -> [AgendaItem] {
        if kind == .event {
            return store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil)).map(Self.item)
        }
        let open = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        return await withCheckedContinuation { cont in
            store.fetchReminders(matching: open) { cont.resume(returning: ($0 ?? []).map(Self.item)) }
        }
    }

    func event(_ item: AgendaItem) -> EKEvent? {
        guard let start = item.start else { return nil }
        let window = store.predicateForEvents(withStart: start.addingTimeInterval(-86_400), end: (item.end ?? start).addingTimeInterval(86_400), calendars: nil)
        return store.events(matching: window).first { $0.eventIdentifier == item.id && $0.startDate == start }
    }

    func reminder(_ item: AgendaItem) -> EKReminder? {
        guard let r = store.calendarItem(withIdentifier: item.id) as? EKReminder, r.refresh(), !r.isCompleted else { return nil }
        return r
    }

    func reread(_ item: AgendaItem) async -> AgendaItem? {
        item.kind == .event ? event(item).map(Self.item) : reminder(item).map(Self.item)
    }

    @discardableResult
    func apply(_ edit: AgendaEdit, to item: AgendaItem, following: Bool) async throws -> AgendaItem? {
        let span: EKSpan = following ? .futureEvents : .thisEvent
        if item.kind == .event {
            guard let e = event(item) else { throw Gone() }
            switch edit {
            case .delete: try store.remove(e, span: span)
            case .change(let new):
                if new.title != item.title { e.title = new.title }
                if new.location != item.location { e.location = new.location }
                if new.start != item.start || new.end != item.end || new.allDay != item.allDay {
                    e.isAllDay = new.allDay
                    e.startDate = new.start
                    e.endDate = new.end
                }
                try store.save(e, span: span)
                return Self.item(e)
            case .complete: throw Gone()
            }
        } else {
            guard let r = reminder(item) else { throw Gone() }
            switch edit {
            case .complete: r.isCompleted = true
            case .delete: try store.remove(r, commit: true); return nil
            case .change(let new):
                if new.title != item.title { r.title = new.title }
                if new.start != item.start || new.allDay != item.allDay, let due = new.start {
                    let parts: Set<Calendar.Component> = new.allDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
                    let comps = AgendaChanges.calendar.dateComponents(parts, from: due)
                    if r.startDateComponents != nil { r.startDateComponents = comps }
                    r.dueDateComponents = comps
                    // An alert set for a fixed moment would still ring at the old one.
                    for alarm in r.alarms ?? [] {
                        guard let at = alarm.absoluteDate else { continue }
                        r.removeAlarm(alarm)
                        r.addAlarm(EKAlarm(absoluteDate: AgendaRules.alarm(at, from: item, to: new) ?? due))
                    }
                    if !new.allDay && (r.alarms ?? []).isEmpty { r.addAlarm(EKAlarm(absoluteDate: due)) }
                }
            }
            try store.save(r, commit: true)
        }
        return nil
    }

    static func alarms(_ item: EKCalendarItem) -> [AgendaAlarm] {
        (item.alarms ?? []).map { a in
            let place = a.structuredLocation.map {
                AgendaPlace(title: $0.title ?? "", latitude: $0.geoLocation?.coordinate.latitude,
                            longitude: $0.geoLocation?.coordinate.longitude, radius: $0.radius, proximity: a.proximity.rawValue)
            }
            return AgendaAlarm(date: a.absoluteDate, offset: a.relativeOffset, place: place)
        }
    }

    static func item(_ e: EKEvent) -> AgendaItem {
        AgendaItem(kind: .event, id: e.eventIdentifier ?? "", title: e.title ?? "", start: e.startDate, end: e.endDate, allDay: e.isAllDay,
                   location: e.location ?? "", notes: e.notes ?? "", url: e.url, alarms: alarms(e),
                   calendar: e.calendar?.title ?? "", calendarID: e.calendar?.calendarIdentifier ?? "",
                   canChange: e.calendar?.allowsContentModifications ?? false,
                   repeats: e.hasRecurrenceRules || e.isDetached, rules: e.recurrenceRules ?? [])
    }

    static func item(_ r: EKReminder) -> AgendaItem {
        let comps = r.dueDateComponents
        return AgendaItem(kind: .reminder, id: r.calendarItemIdentifier, title: r.title ?? "",
                          start: comps.flatMap { AgendaChanges.calendar.date(from: $0) }, allDay: comps != nil && comps?.hour == nil,
                          location: r.location ?? "", notes: r.notes ?? "", url: r.url, priority: r.priority, alarms: alarms(r),
                          calendar: r.calendar?.title ?? "", calendarID: r.calendar?.calendarIdentifier ?? "",
                          canChange: r.calendar?.allowsContentModifications ?? false,
                          repeats: r.hasRecurrenceRules, rules: r.recurrenceRules ?? [])
    }
}

/// A day, a time of day, or both, as the model wrote it. Anything else is nil: nothing is guessed.
struct AgendaWhen: Equatable {
    /// Midnight at the start of the day.
    var day: Date?
    var hour: Int?
    var minute = 0

    static func parse(_ raw: String, _ cal: Calendar) -> AgendaWhen? {
        let t = raw.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ".", with: "")
        if let m = RX.first("^(\\d{4})-(\\d{2})-(\\d{2})(?:[t ](\\d{2}):(\\d{2})(?::\\d{2})?)?$", t) {
            let parts = DateComponents(year: Int(m[1]), month: Int(m[2]), day: Int(m[3]))
            guard let date = cal.date(from: parts), cal.dateComponents([.year, .month, .day], from: date) == parts else { return nil }
            guard !m[4].isEmpty else { return AgendaWhen(day: cal.startOfDay(for: date)) }
            guard let h = Int(m[4]), let mi = Int(m[5]), h < 24, mi < 60 else { return nil }
            return AgendaWhen(day: cal.startOfDay(for: date), hour: h, minute: mi)
        }
        // A bare "5" could be morning or evening, so it needs a colon or am/pm.
        guard let m = RX.first("^(\\d{1,2})(?::(\\d{2}))?\\s*(am|pm)?$", t), !m[2].isEmpty || !m[3].isEmpty,
              var h = Int(m[1]) else { return nil }
        let mi = Int(m[2]) ?? 0
        if !m[3].isEmpty {
            guard (1...12).contains(h) else { return nil }
            h = h % 12 + (m[3] == "pm" ? 12 : 0)
        }
        return h < 24 && mi < 60 ? AgendaWhen(hour: h, minute: mi) : nil
    }

    /// This on top of an old moment: a day alone keeps the time, a time alone keeps the day.
    func moved(_ old: Date, _ cal: Calendar) -> Date? {
        let time = cal.dateComponents([.hour, .minute], from: old)
        return cal.date(bySettingHour: hour ?? time.hour ?? 0, minute: hour == nil ? time.minute ?? 0 : minute, second: 0, of: day ?? old)
    }
}

/// The pure rules: which one is meant, what it becomes, and how it is named.
enum AgendaRules {
    private static let filler: Set<String> = ["the", "my", "a", "an", "reminder", "event", "appointment"]

    static func words(_ text: String) -> [String] {
        let plain = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "['’]", with: "", options: .regularExpression)
        return plain.split { !$0.isLetter && !$0.isNumber }.map { $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : String($0) }
    }

    static func wanted(_ text: String) -> [String] {
        let all = words(text), kept = all.filter { !filler.contains($0) }
        return kept.isEmpty ? all : kept
    }

    private static func onDay(_ i: AgendaItem, _ day: Date, _ cal: Calendar) -> Bool {
        guard let start = i.start, let next = cal.date(byAdding: .day, value: 1, to: day) else { return false }
        if i.kind == .reminder { return start >= day && start < next }
        return start < next && ((i.end ?? start) > day || start >= day)
    }

    private static func fits(_ i: AgendaItem, _ when: AgendaWhen?, _ cal: Calendar) -> Bool {
        if let day = when?.day, !onDay(i, day, cal) { return false }
        guard let hour = when?.hour else { return true }
        guard let start = i.start, !i.allDay else { return false }
        let time = cal.dateComponents([.hour, .minute], from: start)
        return time.hour == hour && time.minute == when?.minute
    }

    /// Every one that has all the words as whole words and fits the day and time, soonest first.
    static func matches(_ items: [AgendaItem], _ query: [String], _ when: AgendaWhen?, _ cal: Calendar) -> [AgendaItem] {
        items.filter { i in
            let title = Set(words(i.title))
            return query.allSatisfy(title.contains) && fits(i, when, cal)
        }.sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
    }

    /// Several match: the one whose whole title was said, if no day or time could single it out.
    static func whole(_ found: [AgendaItem], _ query: [String], _ cal: Calendar) -> AgendaItem? {
        let exact = found.filter { wanted($0.title) == query }
        guard exact.count == 1, let one = exact.first else { return nil }
        guard let start = one.start else { return one }
        let time = cal.dateComponents([.hour, .minute], from: start)
        let own = AgendaWhen(day: cal.startOfDay(for: start), hour: one.allDay ? nil : time.hour, minute: time.minute ?? 0)
        return found.contains { $0 != one && fits($0, own, cal) } ? one : nil
    }

    /// Where a fixed-time alert goes when its reminder moves. A date that gains a time rings then.
    static func alarm(_ at: Date, from old: AgendaItem, to new: AgendaItem) -> Date? {
        guard let due = new.start else { return nil }
        guard let start = old.start, !old.allDay || new.allDay else { return due }
        return at.addingTimeInterval(due.timeIntervalSince(start))
    }

    /// The closest thing to offer when nothing matched: the most alike in words, then the nearest in time.
    static func nearest(_ items: [AgendaItem], _ query: [String], to date: Date) -> AgendaItem? {
        func alike(_ i: AgendaItem) -> Int {
            let title = words(i.title)
            return query.reduce(0) { sum, q in sum + (title.contains(q) ? 2 : title.contains { $0.prefix(3) == q.prefix(3) } ? 1 : 0) }
        }
        func away(_ i: AgendaItem) -> TimeInterval { i.start.map { abs($0.timeIntervalSince(date)) } ?? .greatestFiniteMagnitude }
        return items.min { alike($0) != alike($1) ? alike($0) > alike($1) : away($0) < away($1) }
    }

    /// The item with the new values; nil when they make no sense.
    static func changed(_ old: AgendaItem, title: String, date: AgendaWhen?, end: AgendaWhen?, place: String, _ cal: Calendar) -> AgendaItem? {
        var new = old
        if !title.isEmpty { new.title = title }
        if !place.isEmpty { new.location = place }
        if old.kind == .reminder {
            guard let date else { return new }
            // A time alone for a reminder with no date has no day to go on.
            guard let base = old.start ?? date.day, let due = date.moved(base, cal) else { return nil }
            new.start = due
            new.allDay = date.hour == nil && (old.start == nil || old.allDay)
            return new
        }
        guard date != nil || end != nil else { return new }
        guard let start = old.start, let finish = old.end else { return nil }
        var from = start, to = finish
        new.allDay = old.allDay && date?.hour == nil && end?.hour == nil
        if let date {
            guard let moved = date.moved(start, cal) else { return nil }
            from = moved
            if new.allDay || (!old.allDay && date.hour == nil && !cal.isDate(start, inSameDayAs: finish)) {
                // Whole days, counted on the calendar so that a clock change can't add or lose one.
                let days = cal.dateComponents([.day], from: cal.startOfDay(for: start), to: cal.startOfDay(for: finish)).day ?? 0
                guard let last = cal.date(byAdding: .day, value: days, to: cal.startOfDay(for: from)),
                      let moved = AgendaWhen(day: last).moved(finish, cal) else { return nil }
                to = moved
            } else {
                to = from.addingTimeInterval(old.allDay ? 3600 : finish.timeIntervalSince(start))
            }
        }
        if let end {
            if new.allDay {
                guard let day = end.day, let moved = AgendaWhen(day: day).moved(finish, cal) else { return nil }
                to = moved
            } else {
                // A time alone ends on the start's day, or the next one past midnight; a longer event keeps its last day.
                let last = finish.timeIntervalSince(start) >= 86_400 ? to : from
                guard var moved = end.moved(end.day == nil && end.hour != nil ? last : to, cal) else { return nil }
                if end.day == nil && moved <= from { moved = cal.date(byAdding: .day, value: 1, to: moved) ?? moved }
                to = moved
            }
        }
        guard to > from || (to == from && finish == start) else { return nil }
        new.start = from
        new.end = to
        return new
    }

    private static func text(_ date: Date, _ format: String, _ cal: Calendar) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.dateFormat = format
        return f.string(from: date)
    }

    static func day(_ i: AgendaItem, _ cal: Calendar) -> String {
        guard let start = i.start else { return "No date" }
        let first = text(start, "EEEE d MMMM yyyy", cal)
        guard i.allDay, let end = i.end, !cal.isDate(start, inSameDayAs: end) else { return first }
        return "\(first) to \(text(end, "EEEE d MMMM yyyy", cal))"
    }

    static func time(_ i: AgendaItem, _ cal: Calendar) -> String {
        guard let start = i.start else { return "No time" }
        if i.allDay { return "All day" }
        let from = text(start, "h:mm a", cal)
        guard i.kind == .event, let end = i.end else { return from }
        let to = "\(from) to \(text(end, "h:mm a", cal))"
        return cal.isDate(start, inSameDayAs: end) ? to : "\(to) on \(text(end, "EEEE d MMMM", cal))"
    }

    /// The title with its day and time, as spoken.
    static func named(_ i: AgendaItem, _ cal: Calendar) -> String {
        let title = i.title.isEmpty ? "Untitled" : i.title
        guard i.start != nil else { return "\(title), with no date" }
        return "\(title), \(day(i, cal)), \(i.allDay ? "all day" : time(i, cal))"
    }

    static func card(_ i: AgendaItem, _ cal: Calendar) -> String {
        "Title: \(i.title)\nDay: \(day(i, cal))\nTime: \(time(i, cal))"
            + (i.location.isEmpty ? "" : "\nPlace: \(i.location)") + "\nCalendar: \(i.calendar)"
    }
}

/// The one extra choice an approval sheet can carry; off unless the owner switches it on.
final class ConsentChoice: ObservableObject {
    let label: String
    @Published var on = false
    init(_ label: String) { self.label = label }
}

struct ConsentChoiceSwitch: View {
    @ObservedObject var choice: ConsentChoice
    var body: some View {
        Toggle(isOn: $choice.on) { Text(choice.label).fixedSize(horizontal: false, vertical: true) }
            .frame(minHeight: 44)
    }
}

enum AgendaChanges {
    /// Swapped for stand-ins in tests.
    static var store: AgendaStore = EventKitAgenda()
    static var device: () -> Calendar = { .current }
    /// Read afresh, as the owner may have travelled; Gregorian, as that is how the model writes dates.
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = device().timeZone
        return c
    }
    static var now: () -> Date = { Date() }

    static let names: Set<String> = ["complete_reminder", "change_reminder", "delete_reminder", "change_event", "delete_event"]

    static var specs: [ToolSpec] {
        func spec(_ name: String, _ about: String, _ extra: [String: String] = [:]) -> ToolSpec {
            var props = extra
            props["find"] = "Words from its title, as the owner said them"
            props["calendar"] = "Only to say which one: the name of its calendar or list"
            props["day"] = "Only to say which one: its day now, yyyy-MM-dd, with THH:mm if two share a day"
            return ToolSpec(name: name, description: about, params: ["type": "object", "required": ["find"],
                "properties": props.mapValues { ["type": "string", "description": $0] }])
        }
        let when = "yyyy-MM-dd keeps the time, HH:mm (24 hour) keeps the day, yyyy-MM-ddTHH:mm sets both"
        return [
            spec("complete_reminder", "Mark an open reminder as done."),
            spec("change_reminder", "Rename or move a reminder.", ["title": "New title, only if it changes", "date": "New due date: " + when]),
            spec("delete_reminder", "Delete a reminder."),
            spec("change_event", "Rename or move a Calendar event, or change its end or place.",
                 ["title": "New title, only if it changes", "start": "New start: " + when, "end": "New end, same forms", "place": "New place"]),
            spec("delete_event", "Delete a Calendar event.")
        ]
    }

    @MainActor static func run(_ tool: String, _ a: [String: Any], env: ToolEnv) async -> String {
        let cal = calendar, today = cal.startOfDay(for: now())
        let kind: AgendaKind = tool.hasSuffix("_event") ? .event : .reminder
        let noun = kind == .event ? "event" : "reminder"
        let source = kind == .event ? "calendar" : "reminders"
        func arg(_ key: String) -> String { Tools.s(a, key) }

        let query = AgendaRules.wanted(arg("find"))
        let which = AgendaWhen.parse(arg("day"), cal)
        let dateText = arg(kind == .event ? "start" : "date"), endText = kind == .event ? arg("end") : ""
        let date = AgendaWhen.parse(dateText, cal), end = AgendaWhen.parse(endText, cal)
        let changes = tool.hasPrefix("change_")
        let title = changes ? arg("title") : "", place = tool == "change_event" ? arg("place") : ""
        guard arg("day").isEmpty || which != nil, !changes || ((dateText.isEmpty || date != nil) && (endText.isEmpty || end != nil)) else {
            return env.fail("bad_input", "I couldn't understand that day or time, master. Please say the date, and morning or evening.")
        }
        guard !query.isEmpty || which != nil else { return env.fail("bad_input", "Which \(noun), master? Tell me a word from its title.") }
        if changes && title.isEmpty && place.isEmpty && dateText.isEmpty && endText.isEmpty {
            return env.fail("bad_input", "What should I change, master?")
        }

        // The same rule as list_events and list_reminders, the locked iPhone included.
        let scope = kind == .event ? ReadConsentScope.calendar(days: 366) : ReadConsentScope.reminders(all: true)
        guard await Tools.askRead(env, tool: kind == .event ? "list_events" : "list_reminders", scope: scope,
                                  "Read your \(source)?", "Alfred will look through your \(source) to find that one. Names and times may be sent to \(LLM.company).", approve: "Read \(source)") else {
            return Tools.consentDenied(env, "read your \(source)")
        }
        guard await store.allowed(kind) else { return env.fail("no_access", CalendarService.noAccess) }

        let far = cal.date(byAdding: .day, value: 366, to: today) ?? today
        let from = which?.day ?? now()
        let to = which?.day.flatMap { cal.date(byAdding: .day, value: 1, to: $0) } ?? far
        // An event window that starts at midnight also has to reach back to what ends on that day.
        let named = AgendaRules.words(arg("calendar"))
        var found = AgendaRules.matches(await store.items(kind, from: from, to: to), query, which, cal)
            .filter { named.isEmpty || AgendaRules.words($0.calendar) == named }
        if found.count > 1, let one = AgendaRules.whole(found, query, cal) { found = [one] }
        func told(_ line: String) -> String { Tools.untrusted(env, source, line) }

        if found.isEmpty {
            let around = which?.day ?? now()
            let back = cal.date(byAdding: .day, value: -30, to: min(around, today)) ?? today
            let wide = await store.items(kind, from: back, to: max(far, to))
            guard let near = AgendaRules.nearest(wide, query, to: around) else {
                return env.fail("bad_input", "I can't find that \(noun), master.")
            }
            return env.fail("bad_input", told("I can't find that \(noun), master. The nearest is \(AgendaRules.named(near, cal)). Is that the one?"))
        }
        if found.count > 1 {
            if Set(found.map { "\(AgendaRules.named($0, cal))\n\($0.calendar)" }).count == 1 {
                return env.fail("bad_input", told("There are \(found.count) alike, master: \(AgendaRules.named(found[0], cal)), in \(found[0].calendar). I can't tell them apart, so please use the \(kind == .event ? "Calendar" : "Reminders") app."))
            }
            let same = Set(found.map { AgendaRules.named($0, cal) }).count < found.count
            let list = found.prefix(4).map { AgendaRules.named($0, cal) + (same ? ", in \($0.calendar)" : "") }.joined(separator: "; ")
            let more = found.count > 4 ? " There are more; tell me the day." : ""
            return env.fail("bad_input", told("Which one, master? \(list).\(more)"))
        }

        let old = found[0]
        guard old.canChange else {
            return env.fail("no_access", told("That \(noun) is in \(old.calendar), which I can only read, master."))
        }
        var edit = AgendaEdit.complete
        if tool.hasPrefix("delete_") { edit = .delete }
        if changes {
            guard let new = AgendaRules.changed(old, title: title, date: date, end: end, place: place, cal) else {
                return env.fail("bad_input", "Those times don't fit together, master.")
            }
            guard new != old else { return env.fail("nothing_to_change", told("It is already like that, master.")) }
            edit = .change(new)
        }

        var message = AgendaRules.card(old, cal)
        var choice: ConsentChoice?
        let verb: String, approve: String, done: String
        switch edit {
        case .complete:
            (verb, approve, done) = ("Finish", "Mark as done", "finished")
            if old.repeats { message += "\n\nIt repeats. Only this one is marked as done." }
        case .delete:
            (verb, approve, done) = ("Delete", "Delete", "deleted")
        case .change(let new):
            (verb, approve, done) = ("Change", "Change it", "changed")
            message = "Now:\n\(message)\n\nAfter:\n\(AgendaRules.card(new, cal))"
        }
        if old.repeats && edit != .complete {
            if kind == .event {
                message += "\n\nIt repeats. Only this one, unless you switch on the choice below."
                choice = ConsentChoice("This and all following ones")
            } else {
                message += "\n\nIt repeats, and the iPhone cannot \(verb.lowercased()) just one reminder of a series. Switch on the choice below, or nothing happens."
                choice = ConsentChoice("\(verb) all the following ones too")
            }
        }
        guard await Tools.askAction(env, "\(verb) this \(noun)?", message, approve: approve, action: "\(verb.lowercased()) \(noun)", choice: choice) else {
            return Tools.consentDenied(env, "\(done) that \(noun)")
        }
        let following = choice?.on ?? false
        // Nothing is written on the two refusals below, so the request may still make its one change.
        if kind == .reminder && choice != nil && !following {
            env.sideEffectCount -= 1
            return env.fail("consent_denied", "I haven't \(done) it, master. For just one of them, please use the Reminders app.")
        }
        // The sheet can stay up a long while; what was approved must still be what is there.
        guard await store.reread(old) == old else {
            env.sideEffectCount -= 1
            return env.fail("item_changed", "That \(noun) has changed or gone since I looked, master. I've left it alone.")
        }
        let record = AgendaUndo(old: old, edit: edit, following: following)
        AgendaHistory.keep(record)
        let saved: AgendaItem?
        do { saved = try await store.apply(edit, to: old, following: following) } catch {
            AgendaHistory.records.removeLast()
            return env.fail("save_failed", "The iPhone wouldn't save that, master.")
        }
        await UndoStack.shared.agenda(record, saved: saved)
        var now = old
        if case .change(let new) = edit { now = new }
        let rest = following ? " The following ones too." : ""
        return told("I've \(done) it, master: \(AgendaRules.named(now, cal)).\(rest)")
    }
}
