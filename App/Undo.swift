import CoreLocation
import EventKit
import SwiftUI

/// "Undo that": the last few things Alfred did that can be put back. Kept in memory only.
/// Each is checked for later changes before anything is written, and everything but a change of tone or mode asks first.
@MainActor
final class UndoStack: ObservableObject {
    static let shared = UndoStack()
    static let most = 5
    static let lasts: TimeInterval = 1800

    struct Tone: Equatable { var levels: Personality; var manner: String }
    struct Mode: Equatable { var tutoring: Bool; var quizzing: Bool }

    enum Deed {
        /// As it is now.
        case made(AgendaItem)
        case changed(old: AgendaItem, now: AgendaItem)
        case finished(AgendaItem)
        case deleted(AgendaItem)
        case rings(id: String, label: String, end: Date, alarm: Bool)
        case stopped([OfflineTimers.Running])
        case memory(added: [Fact], removed: [(at: Int, fact: Fact)])
        /// The notes file before and after; nil before means there was no file.
        case note(before: String?, after: String, text: String)
        case tone(before: Tone, after: Tone)
        case mode(before: Mode, after: Mode)
    }

    struct Entry: Identifiable {
        let id = UUID()
        var deed: Deed
        var at: Date
    }

    @Published private(set) var entries: [Entry] = []
    /// The last thing done can't be put back: what it was, so that "undo" never means something older without saying so.
    @Published private(set) var beyond: (what: String, at: Date)?
    private var busy = false

    /// Swapped for stand-ins in tests.
    var now: () -> Date = { Date() }
    var canRing: () async -> Bool = { await FirstStart.shared.canNotify() }
    var notesFile: () -> URL = { Files.root.appendingPathComponent("Jarvis Notes.md") }

    func clear() { entries = []; beyond = nil }

    func keep(_ deed: Deed) {
        beyond = nil
        entries = Array((entries + [Entry(deed: deed, at: now())]).suffix(Self.most))
    }

    func cannot(_ what: String) { beyond = (what, now()) }

    /// The owner erased or replaced his memories: nothing from before is read out or brought back.
    func forgetMemories() {
        entries.removeAll { if case .memory = $0.deed { return true } else { return false } }
    }

    func expire() {
        let live = entries.filter { now().timeIntervalSince($0.at) < Self.lasts }
        if live.count != entries.count { entries = live }
        if let b = beyond, now().timeIntervalSince(b.at) >= Self.lasts { beyond = nil }
    }

    /// What the button would put back; nil when there is no button.
    var offered: String? {
        guard beyond == nil, let last = entries.last, now().timeIntervalSince(last.at) < Self.lasts else { return nil }
        return Self.what(last.deed)
    }

    // MARK: what gets recorded

    /// A tool that did something nobody can take back.
    func ran(_ tool: String) {
        let what = ["web_search": "a web question", "get_news": "a web question", "read_webpage": "a web question",
                    "deep_research": "a web question", "flashlight": "a change to the torch", "set_brightness": "a change of brightness",
                    "copy_to_clipboard": "a copy to the clipboard", "share_screen": "screen sharing", "stop_sharing": "screen sharing",
                    "start_pilot": "the screen pilot"][tool]
        if let what { cannot(what) }
    }

    /// A phone action that was handed to iOS.
    func opened(_ tool: String) {
        cannot(["send_message": "a message I handed over", "send_email": "an email I handed over", "call": "a call",
                "set_timer": "a timer I passed to your shortcut", "set_alarm": "an alarm I passed to your shortcut",
                "run_shortcut": "a shortcut I ran"][tool] ?? "something I opened on the phone")
    }

    func made(_ kind: AgendaKind, id: String) async {
        guard let item = await AgendaChanges.store.find(kind, id: id) else { return cannot("something new I couldn't read back") }
        keep(.made(item))
    }

    func agenda(_ record: AgendaUndo, saved: AgendaItem? = nil) async {
        let old = record.old
        let series = "a change to a repeating series"
        switch record.edit {
        case .complete:
            if old.repeats { cannot(series) } else { keep(.finished(old)) }
        case .delete:
            // A reminder's series is one object and comes back whole; an event's earlier days stayed behind.
            if record.following && old.kind == .event { cannot(series) } else { keep(.deleted(old)) }
        case .change(let new):
            if record.following { return cannot(series) }
            guard let after = await AgendaChanges.store.reread(saved ?? new) else { return cannot("a change I couldn't read back") }
            keep(.changed(old: old, now: after))
        }
    }

    func memory<T>(_ change: () -> T) -> T {
        let before = MemoryStore.shared.facts
        let result = change()
        let after = MemoryStore.shared.facts
        let added = after.filter { !before.contains($0) }
        let removed = before.enumerated().filter { !after.contains($0.element) }.map { (at: $0.offset, fact: $0.element) }
        if !added.isEmpty || !removed.isEmpty { keep(.memory(added: added, removed: removed)) }
        return result
    }

    /// Nil for no file; throws for one that is there and can't be read, which is not an empty one.
    private func notes() throws -> String? {
        let url = notesFile()
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try String(contentsOf: url, encoding: .utf8)
    }

    func note<T>(_ text: String, _ change: () -> T) -> T {
        let before = Result { try notes() }
        let result = change()
        if case .success(let old) = before, let new = try? notes(), new != old { keep(.note(before: old, after: new, text: text)) }
        return result
    }

    private var toneNow: Tone { Tone(levels: Settings.shared.levels, manner: Settings.shared.mannerRaw) }
    private var modeNow: Mode { Mode(tutoring: Tutor.shared.tutoring, quizzing: Tutor.shared.quizzing) }

    func tone(_ change: () -> String?) -> String? {
        let before = toneNow
        let said = change()
        if toneNow != before { keep(.tone(before: before, after: toneNow)) }
        return said
    }

    func mode(_ change: () -> String?) -> String? {
        Tutor.shared.expire()   // a mode that ran out was not switched off by these words
        let before = modeNow
        let said = change()
        if modeNow != before { keep(.mode(before: before, after: modeNow)) }
        return said
    }

    // MARK: the words

    private static func short(_ text: String) -> String {
        "“\(text.count > 60 ? text.prefix(60) + "…" : Substring(text))”"
    }
    private static func name(_ item: AgendaItem) -> String {
        "the \(item.kind == .event ? "event" : "reminder") \(short(item.title.isEmpty ? "Untitled" : item.title))"
    }
    private static func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
    private static func memories(_ facts: [Fact]) -> String {
        facts.count == 1 ? "the memory \(short(facts[0].text))" : "\(facts.count) memories"
    }

    /// What a cancelled lot holds, one or several.
    private static func noun(_ all: [OfflineTimers.Running]) -> String {
        let alarms = all.filter(\.isAlarm).count
        if alarms > 0 && alarms < all.count { return "timers and alarms" }
        return (alarms > 0 ? "alarm" : "timer") + (all.count == 1 ? "" : "s")
    }

    /// What was done, as Alfred says it.
    static func what(_ deed: Deed) -> String {
        switch deed {
        case .made(let i): return "I made \(name(i))"
        case .changed(_, let i): return "I changed \(name(i))"
        case .finished(let i): return "I finished \(name(i))"
        case .deleted(let i): return "I deleted \(name(i))"
        case .rings(_, let label, _, let alarm): return "I set the \(alarm ? "alarm" : "timer") \(short(label))"
        case .stopped(let all): return "I cancelled " + (all.count == 1 ? "the \(noun(all)) \(short(all[0].label))" : "\(all.count) \(noun(all))")
        case .memory(let added, let removed):
            if removed.isEmpty { return "I saved \(memories(added))" }
            return added.isEmpty ? "I forgot \(memories(removed.map(\.fact)))" : "I updated \(memories(added))"
        case .note(_, _, let text): return "I added the note \(short(text))"
        case .tone: return "I changed my tone"
        case .mode(let before, let after):
            if before.quizzing != after.quizzing { return after.quizzing ? "I started a quiz" : "I ended the quiz" }
            return after.tutoring ? "I switched tutor mode on" : "I switched tutor mode off"
        }
    }

    /// The approval sheet; nil for a change of tone or mode, which only the owner's word made.
    private static func sheet(_ deed: Deed) -> (title: String, message: String, approve: String, spokenYes: Bool)? {
        let cal = AgendaChanges.calendar
        switch deed {
        case .made(let i):
            return ("Remove \(name(i))?", "I made this. Removing it:\n\n\(AgendaRules.card(i, cal))", "Remove it", false)
        case .changed(let old, let i):
            return ("Put \(name(i)) back?", "Now:\n\(AgendaRules.card(i, cal))\n\nAfter:\n\(AgendaRules.card(old, cal))", "Put it back", false)
        case .finished(let i):
            return ("Open \(name(i)) again?", "It will be marked as not done.\n\n\(AgendaRules.card(i, cal))", "Mark as not done", false)
        case .deleted(let i):
            var note = i.kind == .event ? "\n\nGuests and attachments do not come back." : ""
            if i.repeats { note += i.kind == .event ? " It comes back once, outside its series." : " The whole series comes back." }
            return ("Bring back \(name(i))?", AgendaRules.card(i, cal) + note, "Bring it back", false)
        case .rings(_, let label, let end, let alarm):
            let noun = alarm ? "alarm" : "timer"
            return ("Cancel the \(noun) \(short(label))?", "\(label), at \(clock(end))", "Cancel \(noun)", true)
        case .stopped(let all):
            let verb = all.contains(where: \.isAlarm) ? "Set" : "Start"
            return (all.count == 1 ? "\(verb) the \(noun(all)) \(short(all[0].label)) again?" : "\(verb) these \(all.count) \(noun(all)) again?",
                    all.map { OfflineTimers.line($0) }.joined(separator: "\n"), "\(verb) again", true)
        case .memory(let added, let removed):
            let gone = added.map { "- " + $0.text }.joined(separator: "\n"), back = removed.map { "- " + $0.fact.text }.joined(separator: "\n")
            if removed.isEmpty { return ("Forget what I just saved?", gone, "Forget it", false) }
            if added.isEmpty { return ("Remember it again?", back, "Remember", false) }
            return ("Put the old memory back?", "Now:\n\(gone)\n\nBefore:\n\(back)", "Put it back", false)
        case .note(_, _, let text): return ("Remove the note I added?", text, "Remove note", false)
        case .tone, .mode: return nil
        }
    }

    // MARK: asked for

    private static let asks: Set<String> = ["undo", "undo that", "undo it", "put it back", "put that back", "take that back", "take it back"]
    private static let lists: Set<String> = ["what can you undo", "what can be undone", "what can you put back"]

    /// `words` as Assistant.nameless leaves them: only a whole, clear sentence counts.
    func heard(_ words: String) async -> String? {
        if Self.lists.contains(words) { return list() }
        var t = words
        for lead in ["can you ", "could you "] where t.hasPrefix(lead) { t.removeFirst(lead.count) }
        return Self.asks.contains(t) ? await putBack() : nil
    }

    private func list() -> String {
        expire()
        if DeviceLock.isLocked { return DeviceLock.line }
        let last = beyond.map { "The last thing, \($0.what), can't be undone. " } ?? ""
        if entries.isEmpty { return last + (beyond == nil ? "I have nothing to undo, master." : "There is nothing else, master.") }
        return last + "I can put these back, master, newest first: " + entries.reversed().map { Self.what($0.deed) }.joined(separator: "; ") + "."
    }

    func putBack() async -> String {
        expire()
        if let b = beyond {
            if DeviceLock.isLocked { return DeviceLock.line }
            beyond = nil
            return "That was \(b.what), master, which can't be undone" + (entries.isEmpty ? "." : "; say “undo” again for the one before.")
        }
        guard let entry = entries.last else { return "I have nothing to undo, master." }
        guard !busy else { return "One moment, master." }
        busy = true
        defer { busy = false }
        var sheet = Self.sheet(entry.deed)
        if case .stopped(let all) = entry.deed, let late = passed(all), !ahead(all).isEmpty {
            sheet = Self.sheet(.stopped(ahead(all)))
            sheet?.message += "\n" + late
        }
        if sheet != nil && DeviceLock.isLocked { return DeviceLock.line }
        if let kind = Self.kind(entry.deed), !(await AgendaChanges.store.allowed(kind)) { return CalendarService.noAccess }
        if let why = await stale(entry.deed) { return drop(entry, why) }
        if let sheet {
            let a = Assistant.shared
            guard a.canShowPrompt else {
                log(.waited, "needs_approval")
                return "I need you to open Alfred to approve that, master."
            }
            let trips = a.backgroundCount
            let plan = sheet.title.dropLast()
            guard await a.requestConsent(title: sheet.title, message: sheet.message, approveTitle: sheet.approve, phase: .approving,
                                         spokenYes: sheet.spokenYes, spoken: "\(plan), master?") else {
                let left = await a.leftScreen(since: trips)
                log(left ? .waited : .declined, left ? "needs_approval" : "consent_denied")
                return left ? "I need you to open Alfred to approve that, master." : "I've left it as it is, master. You didn't approve it."
            }
            // The sheet can stay up a long while.
            guard entries.contains(where: { $0.id == entry.id }) else { return "That is no longer mine to undo, master." }
            if DeviceLock.isLocked { return DeviceLock.line }
            if let why = await stale(entry.deed) { return drop(entry, why) }
        }
        do {
            let said = try await apply(entry.deed)
            entries.removeAll { $0.id == entry.id }
            log(.done, "ok")
            return said
        } catch is Silent {
            return "Notifications are off, so it would not ring, master. Allow them in iPhone Settings for Alfred."
        } catch {
            log(.failed, "save_failed")
            return "The iPhone wouldn't save that, master."
        }
    }

    private func log(_ outcome: ActionOutcome, _ code: String) {
        ActionLogStore.shared.record(tool: "undo", outcome: outcome, code: code)
    }

    /// A thing that can't be put back any more leaves the list, so the next "undo" goes further back.
    private func drop(_ entry: Entry, _ why: String) -> String {
        entries.removeAll { $0.id == entry.id }
        log(.failed, "item_changed")
        return why
    }

    private static func kind(_ deed: Deed) -> AgendaKind? {
        switch deed {
        case .made(let i), .finished(let i), .deleted(let i), .changed(_, let i): return i.kind
        default: return nil
        }
    }

    /// Why it can't be put back now; nil while nothing else has touched it.
    private func stale(_ deed: Deed) async -> String? {
        let changed = "That has changed since, master, so I've left it alone."
        let store = AgendaChanges.store
        switch deed {
        case .made(let i), .changed(_, let i): return await store.reread(i) == i ? nil : changed
        case .finished(let i): return await store.done(i) == i ? nil : changed
        case .deleted(let i): return await store.reread(i) == nil ? nil : changed
        case .rings(let id, _, let end, let alarm):
            if end <= now() { return "That one has already rung, master." }
            return (alarm ? OfflineTimers.alarms() : OfflineTimers.running()).contains { $0.id == id } ? nil : changed
        case .stopped(let all):
            if ahead(all).isEmpty { return "Its time has already passed, master." }
            return (OfflineTimers.running() + OfflineTimers.alarms()).contains { t in all.contains { $0.id == t.id } } ? changed : nil
        case .memory(let added, let removed):
            let facts = MemoryStore.shared.facts
            let back = removed.contains { r in facts.contains { $0.id == r.fact.id || $0.text == r.fact.text } && !added.contains { $0.text == r.fact.text } }
            return added.allSatisfy(facts.contains) && !back ? nil : changed
        case .note(_, let after, _):
            do { return try notes() == after ? nil : changed } catch { return "I can't read your notes just now, master." }
        case .tone(_, let after): return toneNow == after ? nil : changed
        case .mode(_, let after): return modeNow == after ? nil : changed
        }
    }

    /// Of timers cancelled together, those still to ring.
    private func ahead(_ all: [OfflineTimers.Running]) -> [OfflineTimers.Running] { all.filter { $0.end > now() } }

    private func passed(_ all: [OfflineTimers.Running]) -> String? {
        let late = all.filter { $0.end <= now() }.map { Self.short($0.label) }
        return late.isEmpty ? nil : "The time for \(late.joined(separator: " and ")) has already passed."
    }

    private struct Silent: Error {}

    private func apply(_ deed: Deed) async throws -> String {
        let store = AgendaChanges.store
        switch deed {
        case .made(let i):
            try await store.apply(.delete, to: i, following: false)
            return "I've removed \(Self.name(i)), master."
        case .changed(let old, let i):
            try await store.restore(old, over: i)
            return "I've put \(Self.name(old)) back as it was, master."
        case .finished(let i):
            try await store.reopen(i)
            return "\(Self.name(i)) is open again, master.".capitalizedFirst
        case .deleted(let i):
            follow(i, try await store.create(i))
            return "I've brought back \(Self.name(i)), master."
        case .rings(let id, let label, _, let alarm):
            if let timer = (OfflineTimers.running() + OfflineTimers.alarms()).first(where: { $0.id == id }) { await OfflineTimers.cancel(timer) }
            else { Notify.cancel(id) }
            return "I've cancelled the \(alarm ? "alarm" : "timer") \(Self.short(label)), master."
        case .stopped(let all):
            guard await canRing() else { throw Silent() }
            let late = passed(all).map { " " + $0 } ?? ""
            let live = ahead(all)
            for t in live {
                _ = OfflineTimers.add(label: t.label, end: t.end, id: t.id, alarm: t.isAlarm)
                if t.isAlarm {
                    let notice = OfflineTimers.notice(t.label, at: t.end)
                    await Notify.schedule(title: notice.title, body: notice.body, at: t.end, id: t.id)
                } else {
                    await Notify.schedule(title: "⏱ \(t.label) done", body: "Your timer finished.", at: t.end, id: t.id)
                    _ = LiveTimer.start(label: t.label, endDate: t.end)
                }
            }
            let alarms = live.filter(\.isAlarm).count
            let again = alarms == 0 ? (live.count == 1 ? "The timer is running again, master." : "The timers are running again, master.")
                : alarms < live.count ? "Your timers and alarms are set again, master."
                : (live.count == 1 ? "The alarm is set again, master." : "The alarms are set again, master.")
            return again + late
        case .memory(let added, let removed):
            let memory = MemoryStore.shared
            memory.facts.removeAll { added.contains($0) }
            for r in removed { memory.facts.insert(r.fact, at: min(r.at, memory.facts.count)) }
            memory.save()
            return removed.isEmpty ? "I've forgotten it again, master." : "I've put your memory back, master."
        case .note(let before, _, _):
            if let before { try Protect.write(Data(before.utf8), to: notesFile()) }
            else { try FileManager.default.removeItem(at: notesFile()) }
            return "I've removed that note, master."
        case .tone(let before, _):
            Settings.shared.levels = before.levels
            Settings.shared.mannerRaw = before.manner
            return "I've put my tone back as it was, master."
        case .mode(let before, let after):
            Tutor.shared.put(tutoring: before.tutoring, quizzing: before.quizzing)
            if before.quizzing != after.quizzing { return before.quizzing ? "The quiz is on again, master." : "The quiz is off again, master." }
            return before.tutoring ? "Tutor mode is on again, master." : "Tutor mode is off again, master."
        }
    }

    /// What was brought back is a new object to the iPhone. Earlier entries about the old one keep what they
    /// recorded and take the new identifier, so that they can still tell whether anything else touched it.
    private func follow(_ gone: AgendaItem, _ back: AgendaItem) {
        // A series shares one identifier, so there the start tells the occurrences apart.
        let series = gone.repeats && gone.kind == .event
        var start = gone.start
        func ours(_ i: AgendaItem) -> Bool { i.id == gone.id && (!series || i.start == start) }
        func renamed(_ i: AgendaItem) -> AgendaItem {
            var j = i
            (j.id, j.repeats) = (back.id, back.repeats)
            return j
        }
        // As the iPhone reads it back, where the entry saw it just as it was deleted.
        func moved(_ i: AgendaItem) -> AgendaItem { i == gone ? back : renamed(i) }
        for n in entries.indices.reversed() {
            switch entries[n].deed {
            case .made(let i) where ours(i): entries[n].deed = .made(moved(i))
            case .finished(let i) where ours(i): entries[n].deed = .finished(moved(i))
            case .changed(let old, let i) where ours(i):
                start = old.start
                entries[n].deed = .changed(old: renamed(old), now: moved(i))
            default: break
            }
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Under Alfred's last answer, while there is something to put back.
struct UndoButton: View {
    @ObservedObject private var undo = UndoStack.shared

    var body: some View {
        if let what = undo.offered {
            Button { Task { Assistant.shared.tell(await undo.putBack()) } } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .background(Capsule().stroke(Theme.accent.opacity(0.5)).padding(.vertical, 6))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
            .accessibilityLabel("Undo: \(what)")
            // Takes it away once the half hour is over.
            .task {
                while !Task.isCancelled {
                    undo.expire()
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                }
            }
        }
    }
}

// MARK: - what the iPhone's calendar needs for putting back

extension AgendaStore {
    func find(_ kind: AgendaKind, id: String) async -> AgendaItem? { nil }
    func done(_ item: AgendaItem) async -> AgendaItem? { nil }
    func reopen(_ item: AgendaItem) async throws { throw CocoaError(.featureUnsupported) }
    func restore(_ old: AgendaItem, over current: AgendaItem) async throws { throw CocoaError(.featureUnsupported) }
    func create(_ item: AgendaItem) async throws -> AgendaItem { throw CocoaError(.featureUnsupported) }
}

extension EventKitAgenda {
    func find(_ kind: AgendaKind, id: String) async -> AgendaItem? {
        if kind == .event { return store.event(withIdentifier: id).map(Self.item) }
        return (store.calendarItem(withIdentifier: id) as? EKReminder).flatMap { $0.isCompleted ? nil : Self.item($0) }
    }

    private func completed(_ item: AgendaItem) -> EKReminder? {
        guard let r = store.calendarItem(withIdentifier: item.id) as? EKReminder, r.refresh(), r.isCompleted else { return nil }
        return r
    }

    func done(_ item: AgendaItem) async -> AgendaItem? { completed(item).map(Self.item) }

    func reopen(_ item: AgendaItem) async throws {
        guard let r = completed(item) else { throw CocoaError(.fileNoSuchFile) }
        r.isCompleted = false
        try store.save(r, commit: true)
    }

    static func alarm(_ a: AgendaAlarm) -> EKAlarm {
        let alarm = a.date.map { EKAlarm(absoluteDate: $0) } ?? EKAlarm(relativeOffset: a.offset)
        if let p = a.place {
            let spot = EKStructuredLocation(title: p.title)
            if let lat = p.latitude, let lon = p.longitude { spot.geoLocation = CLLocation(latitude: lat, longitude: lon) }
            spot.radius = p.radius
            alarm.structuredLocation = spot
            alarm.proximity = EKAlarmProximity(rawValue: p.proximity) ?? .none
        }
        return alarm
    }

    private func due(_ item: AgendaItem) -> DateComponents? {
        let parts: Set<Calendar.Component> = item.allDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
        return item.start.map { AgendaChanges.calendar.dateComponents(parts, from: $0) }
    }

    func restore(_ old: AgendaItem, over current: AgendaItem) async throws {
        if current.kind == .event {
            guard let e = event(current) else { throw CocoaError(.fileNoSuchFile) }
            e.title = old.title
            if old.location != current.location { e.location = old.location }
            e.isAllDay = old.allDay
            e.startDate = old.start
            e.endDate = old.end
            if old.alarms != current.alarms { e.alarms = old.alarms.map(Self.alarm) }
            try store.save(e, span: .thisEvent)
        } else {
            guard let r = reminder(current) else { throw CocoaError(.fileNoSuchFile) }
            r.title = old.title
            if old.start != current.start || old.allDay != current.allDay {
                if r.startDateComponents != nil { r.startDateComponents = due(old) }
                r.dueDateComponents = due(old)
            }
            if old.alarms != current.alarms { r.alarms = old.alarms.map(Self.alarm) }
            try store.save(r, commit: true)
        }
    }

    func create(_ item: AgendaItem) async throws -> AgendaItem {
        // Its own calendar or nothing: the default one could be shared with others.
        guard let calendar = store.calendar(withIdentifier: item.calendarID) else { throw CocoaError(.fileNoSuchFile) }
        if item.kind == .event {
            let e = EKEvent(eventStore: store)
            e.calendar = calendar
            e.title = item.title
            e.isAllDay = item.allDay
            e.startDate = item.start
            e.endDate = item.end
            e.location = item.location.isEmpty ? nil : item.location
            e.notes = item.notes.isEmpty ? nil : item.notes
            e.url = item.url
            e.alarms = item.alarms.map(Self.alarm)
            try store.save(e, span: .thisEvent)
            return Self.item(e)
        }
        let r = EKReminder(eventStore: store)
        r.calendar = calendar
        r.title = item.title
        r.location = item.location.isEmpty ? nil : item.location
        r.notes = item.notes.isEmpty ? nil : item.notes
        r.url = item.url
        r.priority = item.priority
        r.dueDateComponents = due(item)
        r.alarms = item.alarms.map(Self.alarm)
        r.recurrenceRules = item.rules.isEmpty ? nil : item.rules
        try store.save(r, commit: true)
        return Self.item(r)
    }
}
