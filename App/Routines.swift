import CryptoKit
import Foundation
import SwiftUI
import UserNotifications

/// Several steps with one sentence. A routine is not an approval: every step goes through Tools.run alone,
/// in a session of its own, so the same gate asks as when the owner asks for that one thing.
struct Routine: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var steps: [RoutineStep]
    var on = false
    /// Minutes after midnight for a notification to tap; iOS lets no app start by itself.
    var minute: Int? = nil
}

struct RoutineStep: Codable, Identifiable, Equatable {
    var id = UUID()
    var tool: String
    var args: [String: String] = [:]
}

/// What a step may be. Anything that is not in `all` is never run.
struct StepKind {
    struct Field {
        let key: String
        let label: String
        var options: [String] = []
        var optional = false
    }
    let tool: String
    let title: String
    /// Completes "I couldn't …".
    let deed: String
    var fields: [Field] = []
    /// Ends in another app, so it is done last and only one of these per routine.
    var opens = false

    static let all: [StepKind] = [
        StepKind(tool: "say", title: "Say something", deed: "say that", fields: [Field(key: "text", label: "What to say")]),
        StepKind(tool: "get_weather", title: "Weather", deed: "get the weather", fields: [Field(key: "place", label: "Place (empty: where you are)", optional: true)]),
        StepKind(tool: "list_events", title: "Agenda", deed: "read your calendar", fields: [Field(key: "day", label: "Day", options: ["today", "tomorrow"])]),
        StepKind(tool: "list_reminders", title: "Reminders", deed: "read your reminders", fields: [Field(key: "scope", label: "Which", options: ["today", "all"])]),
        StepKind(tool: "device_status", title: "Battery", deed: "check the battery"),
        StepKind(tool: "set_alarm", title: "Alarm", deed: "set the alarm", fields: [Field(key: "time", label: "Time, like 07:00"), Field(key: "ask", label: "Ask me first", options: ["yes", "no"])]),
        StepKind(tool: "set_timer", title: "Timer", deed: "set the timer", fields: [Field(key: "minutes", label: "Minutes"), Field(key: "label", label: "Name", optional: true)]),
        StepKind(tool: "create_reminder", title: "New reminder", deed: "add the reminder", fields: [Field(key: "title", label: "Remind me to"), Field(key: "due", label: "When, like 18:00", optional: true)]),
        StepKind(tool: "flashlight", title: "Flashlight", deed: "switch the flashlight", fields: [Field(key: "on", label: "On", options: ["true", "false"])]),
        StepKind(tool: "set_brightness", title: "Brightness", deed: "set the brightness", fields: [Field(key: "level", label: "Percent, 0 to 100")]),
        StepKind(tool: "run_shortcut", title: "Run a shortcut", deed: "run the shortcut", fields: [Field(key: "name", label: "Shortcut name"), Field(key: "input", label: "Input", optional: true)], opens: true),
        StepKind(tool: "open_app", title: "Open an app", deed: "open the app", fields: [Field(key: "name", label: "App name")], opens: true),
        StepKind(tool: "play_music", title: "Music", deed: "find the music", fields: [Field(key: "query", label: "What to play"), Field(key: "app", label: "App", options: ["apple", "spotify"])], opens: true),
        StepKind(tool: "directions", title: "Directions", deed: "get the directions", fields: [Field(key: "destination", label: "Where to"), Field(key: "mode", label: "By", options: ["driving", "walking", "transit"])], opens: true),
        StepKind(tool: "send_message", title: "Text message", deed: "prepare the message", fields: [Field(key: "to", label: "Phone number or email"), Field(key: "body", label: "Message")], opens: true),
        StepKind(tool: "send_email", title: "Email", deed: "prepare the email", fields: [Field(key: "to", label: "Email address"), Field(key: "subject", label: "Subject", optional: true), Field(key: "body", label: "Message")], opens: true),
        StepKind(tool: "call", title: "Call", deed: "prepare the call", fields: [Field(key: "number", label: "Phone number")], opens: true),
        StepKind(tool: "delete_reminder", title: "Delete a reminder", deed: "delete the reminder", fields: [Field(key: "find", label: "Words from its title")]),
        StepKind(tool: "delete_event", title: "Delete an event", deed: "delete the event", fields: [Field(key: "find", label: "Words from its title")]),
        StepKind(tool: "forget", title: "Delete a memory", deed: "delete the memory", fields: [Field(key: "about", label: "What to forget")])
    ]
    static func of(_ tool: String) -> StepKind? { all.first { $0.tool == tool } }

    func step() -> RoutineStep {
        RoutineStep(tool: tool, args: Dictionary(uniqueKeysWithValues: fields.compactMap { f in f.options.first.map { (f.key, $0) } }))
    }
}

/// The routines and their file. A file that is broken, edited by hand or holds anything unknown gives no
/// routine at all, and is not written over until the owner says to start again.
@MainActor final class Routines: ObservableObject {
    static let shared = Routines()
    static let mostSteps = 8
    static let most = 20
    static let version = 1
    static let unreadableLine = "I can't read your routines, master, so I won't run any."
    static let silentLine = "Notifications are off, master, so no reminder will come. Allow them in iPhone Settings for Alfred."

    @Published private(set) var list: [Routine] = []
    @Published private(set) var unreadable = false

    /// A time was saved but notifications are off.
    @Published private(set) var silent = false

    /// Changed only by tests.
    var pending: () async -> [String] = { await UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier) }
    var cancel: (String) -> Void = { Notify.cancel($0) }
    var offline: () -> Bool = { NetMonitor.shared.status == "offline" }
    /// Changed only by tests.
    var url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ultron/routines.json")
    #if os(iOS)
    var writing: Data.WritingOptions = [.atomic, .completeFileProtection]
    #else
    var writing: Data.WritingOptions = [.atomic]
    #endif
    /// Each "stop" counts up; a run that sees a new one ends.
    private var stops = 0
    /// The one "Try it" or a tapped notification wants run, saved or switched on or not.
    private var wanted: Routine?

    init() { load() }

    // MARK: ready-made
    static func readyMade() -> [Routine] {
        func step(_ tool: String, _ args: [String: String] = [:]) -> RoutineStep { RoutineStep(tool: tool, args: args) }
        return [
            Routine(name: "Good morning", steps: [step("get_weather"), step("list_events", ["day": "today"]), step("list_reminders", ["scope": "today"])]),
            Routine(name: "Good night", steps: [step("list_events", ["day": "tomorrow"]), step("set_alarm", ["time": "07:00", "ask": "yes"])]),
            Routine(name: "Leaving home", steps: [step("get_weather"), step("device_status"),
                                                  step("say", ["text": "Where are we off to, master? Say directions to, and the place."])])
        ]
    }

    // MARK: rules
    private static func key(_ name: String) -> String {
        Assistant.nameless(name).replacingOccurrences(of: "^my | routine$", with: "", options: .regularExpression)
    }

    private static let taken: Set<String> = [
        "", "stop", "cancel", "undo", "yes", "no", "ok", "okay", "sure", "yeah", "yep", "never mind", "nevermind", "that's all", "thats all",
        "thanks", "thank you", "goodbye", "bye", "no thanks", "go to sleep", "sleep mode", "mute", "start listening", "wake up", "always listen",
        "help", "repeat", "go on", "continue", "keep it", "keep that", "forget it", "leave it", "do it", "go ahead", "make a problem note",
        "just tell me", "tutor mode", "quiz me"
    ]

    /// Why a name can't be used, or nil. `others` are the names of the other routines.
    static func nameProblem(_ name: String, others: [String]) -> String? {
        let plain = Assistant.nameless(name), short = key(name)
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the routine a name, master." }
        if name.count > 40 { return "That name is too long, master." }
        let first = plain.split(separator: " ").first.map(String.init) ?? ""
        if taken.contains(plain) || taken.contains(short) || ["stop", "cancel", "undo", "run"].contains(first)
            || Assistant.spokenAnswer(name) != nil || SelfCheck.isRequest(plain) || Assistant.stopsPilot(plain) || Assistant.stopsSharing(plain)
            || Settings.shared.levels.changed(by: plain) != nil || UsageToday.shared.answer(to: plain) != nil
            || plain.range(of: "\\b(tutor|tutoring|quiz|quizzing)\\b", options: .regularExpression) != nil
            || OfflineParser.parse(name) != .unknown {
            return "“\(name)” already means something else to me, master. Choose another name."
        }
        if others.contains(where: { key($0) == short }) { return "You already have a routine by that name, master." }
        return nil
    }

    static func stepProblem(_ step: RoutineStep) -> String? {
        guard let kind = StepKind.of(step.tool), Set(step.args.keys).isSubset(of: kind.fields.map(\.key)) else {
            return "I don't know that step, master."
        }
        for field in kind.fields {
            let value = (step.args[field.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty {
                if field.optional { continue }
                return "\(kind.title): fill in “\(field.label)”, master."
            }
            if value.count > 500 { return "\(kind.title): that is too long, master." }
            if !field.options.isEmpty && !field.options.contains(value) { return "\(kind.title): choose “\(field.label)”, master." }
        }
        let a = step.args
        switch step.tool {
        case "set_alarm" where (a["time"] ?? "").range(of: "^\\s*\\d{1,2}(:\\d{2})?\\s*([ap]\\.?(m\\.?)?)?\\s*$", options: [.regularExpression, .caseInsensitive]) == nil
            || Tools.parseWhen(a["time"] ?? "") == nil: return "Alarm: give a time like 07:00, master."
        case "set_timer" where !(Double(a["minutes"] ?? "").map { $0 > 0 && $0 <= 10_080 } ?? false): return "Timer: give the minutes as a number, master."
        case "set_brightness" where ActionGate.brightness(a["level"]) == nil: return "Brightness: give 0 to 100, master."
        // Tools would drop a time it can't read and add a reminder that never rings.
        case "create_reminder" where a["due"] != nil && !(a["due"] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
            && Tools.parseWhen(a["due"] ?? "") == nil: return "New reminder: give a time like 18:00, master."
        default: return nil
        }
    }

    static func problem(_ r: Routine, others: [String]) -> String? {
        nameProblem(r.name, others: others) ?? stepsProblem(r)
    }

    /// What can't change with the settings, so it may judge the whole file.
    private static func stepsProblem(_ r: Routine) -> String? {
        if r.steps.isEmpty { return "Add a step, master." }
        if r.steps.count > mostSteps { return "A routine has at most eight steps, master." }
        if let m = r.minute, !(0..<1440).contains(m) { return "That time won't do, master." }
        if r.steps.filter({ StepKind.of($0.tool)?.opens == true }).count > 1 { return "Only one step may open another app, master." }
        return r.steps.lazy.compactMap(stepProblem).first
    }

    // MARK: the file
    private struct Stored: Codable { var version: Int; var routines: [Routine]; var check: String }

    private static func check(_ routines: [Routine]) -> String {
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        return SHA256.hash(data: (try? enc.encode(routines)) ?? Data()).map { String(format: "%02x", $0) }.joined()
    }

    static func encode(_ routines: [Routine]) -> Data {
        (try? JSONEncoder().encode(Stored(version: version, routines: routines, check: check(routines)))) ?? Data()
    }

    /// nil for anything that is not wholly right.
    static func decode(_ data: Data) -> [Routine]? {
        guard let s = try? JSONDecoder().decode(Stored.self, from: data), s.version == version, s.check == check(s.routines),
              s.routines.count <= most, Set(s.routines.map(\.id)).count == s.routines.count else { return nil }
        // Not the names: a new wake word must not lose every routine. A clashing one is just not heard.
        guard s.routines.allSatisfy({ stepsProblem($0) == nil }) else { return nil }
        return s.routines
    }

    func load() {
        do {
            let read = Self.decode(try Data(contentsOf: url))
            list = read ?? []
            unreadable = read == nil
        } catch {
            // Only a file that isn't there is a first start; one that can't be opened may hold the owner's own.
            let missing = (error as? CocoaError)?.code == .fileReadNoSuchFile
            list = missing ? Self.readyMade() : []
            unreadable = !missing
        }
    }

    private func write(_ new: [Routine]) -> String? {
        guard !unreadable else { return Self.unreadableLine }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try Self.encode(new).write(to: url, options: writing) } catch { return "I couldn't save that, master." }
        schedule(old: list, new: new)
        list = new
        return nil
    }

    /// Saves a new or changed routine; the sentence says why not.
    func save(_ r: Routine) -> String? {
        var new = list
        if let p = Self.problem(r, others: new.filter { $0.id != r.id }.map(\.name)) { return p }
        if let at = new.firstIndex(where: { $0.id == r.id }) { new[at] = r }
        else if new.count < Self.most { new.append(r) }
        else { return "You have enough routines, master. Delete one first." }
        return write(new)
    }

    func delete(_ r: Routine) async {
        guard await Assistant.shared.requestConsent(title: "Delete this routine?", message: "“\(r.name)” and its steps will be gone.",
                                                    approveTitle: "Delete routine", phase: .approving) else { return }
        _ = write(list.filter { $0.id != r.id })
    }

    /// The way out of a file that can't be read: it is replaced, so it asks.
    func startAgain() async {
        guard unreadable, await Assistant.shared.requestConsent(title: "Start your routines again?", message: "The routines file can't be read. It will be replaced by the three ready-made ones, all off.",
                                                                approveTitle: "Replace", phase: .approving) else { return }
        // The old file's ids can't be read, so every routine's notification goes.
        for id in await pending() where id.hasPrefix("routine-") { cancel(id) }
        unreadable = false
        list = []
        _ = write(Self.readyMade())
    }

    private func schedule(old: [Routine], new: [Routine]) {
        for r in old { cancel("routine-" + r.id.uuidString) }
        let timed = new.filter { $0.on && $0.minute != nil }
        guard !timed.isEmpty else { silent = false; return }
        Task {
            silent = !(await FirstStart.shared.canNotify())
            for r in timed {
                let m = r.minute ?? 0
                await Notify.daily(hour: m / 60, minute: m % 60, id: "routine-" + r.id.uuidString, title: r.name,
                                   body: "Tap and I'll begin, master.", info: ["routine": r.id.uuidString])
            }
        }
    }

    /// Why a saved routine isn't heard any more, or nil.
    func clash(_ r: Routine) -> String? { Self.nameProblem(r.name, others: list.filter { $0.id != r.id }.map(\.name)) }

    // MARK: starting
    /// Only the whole name as a sentence, or "run my … routine". Routines that are off are not heard.
    func match(_ text: String) -> Routine? {
        let said = Assistant.nameless(text)
        // Speech recognition may write "Good night" as one word.
        func joined(_ s: String) -> String { s.filter { $0 != " " } }
        return list.first { r in
            guard r.on, clash(r) == nil else { return false }
            let name = NSRegularExpression.escapedPattern(for: Self.key(r.name))
            return joined(said) == joined(Assistant.nameless(r.name))
                || said.range(of: "^(?:(?:can|could|will|would) you )?(?:run|start) (?:my |the )?\(name)(?: routine)?$", options: .regularExpression) != nil
        }
    }

    /// Runs one now, through the same path as a spoken name, so Stop ends it too.
    func start(_ r: Routine) {
        wanted = r
        Assistant.shared.homeAsked += 1   // the answer is written on Alfred's own tab
        Assistant.shared.run(Self.sentence(r), speak: true)
    }

    private static func sentence(_ r: Routine) -> String { "run my \(r.name) routine" }

    func tapped(_ id: String) {
        Task {
            guard await Assistant.shared.waitUntilActive() else { return }
            if unreadable { load() }
            if let r = list.first(where: { $0.on && $0.id.uuidString == id }) { start(r) }
        }
    }

    /// Every request passes here; nil when it names no routine.
    func heard(_ text: String) async -> AgentOutcome? {
        let one = wanted
        wanted = nil
        // Only the request start() made: another one that got in first drops it.
        if let one, text == Self.sentence(one) { return await run(one) }
        // "Alfred, learn this", "unlearn …" and "what have you learned" live in Learn.swift; nil for any other request.
        if let learned = await LearnStore.shared.heard(text) { return learned }
        // The next words after a question of his are its answer.
        guard !OfflineBrain.shared.awaitsAnswer else { return nil }
        if unreadable { load() }
        if unreadable {
            return Assistant.nameless(text).range(of: "^(run|start) .*routine$", options: .regularExpression) != nil
                ? AgentOutcome(text: Self.unreadableLine, actions: []) : nil
        }
        guard let r = match(text) else { return nil }
        return await run(r)
    }

    // MARK: running
    func stop() { stops += 1 }

    /// "Stop" over a sheet ends the whole routine; a plain "no" refuses only that step.
    func heardNo(_ text: String) { if ["stop", "cancel"].contains(Assistant.nameless(text)) { stop() } }

    private enum Result { case done(String), no(String), failed(String), waiting(String) }

    func run(_ r: Routine) async -> AgentOutcome {
        let mine = stops
        /// What he says at the end, in the order of the steps; `words` are the owner's own.
        var parts: [(text: String, words: Bool)] = []
        var readyAt: Int?
        var opens: PendingAction?
        /// Why he had to stop without asking.
        var blocked: String?
        var ended: Bool { stops != mine || Task.isCancelled }
        for (at, step) in r.steps.enumerated() {
            if ended { break }
            // Checked here too: nothing unknown is run, wherever the routine came from.
            guard Self.stepProblem(step) == nil, let kind = StepKind.of(step.tool) else {
                parts.append(("I skipped a step I don't know", false)); continue
            }
            if step.tool == "say" { parts.append((step.args["text"] ?? "", true)); continue }
            let queued = opens != nil
            let result = await perform(step, kind, opens: &opens)
            if ended { break }
            if !queued && opens != nil { readyAt = parts.count }
            let problem: String
            switch result {
            case .done(let line), .no(let line): parts.append((line, false)); continue
            // Nothing can be asked now, so he stops here.
            case .waiting(let line): blocked = line; stop(); continue
            case .failed(let line): parts.append((line, false)); problem = line
            }
            if at < r.steps.count - 1 {
                let on = await Assistant.shared.requestConsent(title: "Go on with your routine?", message: "\(problem). Shall I do the other steps?",
                                                               approveTitle: "Go on", phase: .approving, spokenYes: true, spoken: "\(problem). Shall I go on?")
                if !on { stop() }
            }
        }
        // His own words may be private, and anyone can be asking a locked iPhone.
        let hidden = DeviceLock.isLocked && !ended && parts.contains { $0.words }
        // Stopped means nothing more happens: what was prepared is not opened, or called ready.
        if ended, let at = readyAt { parts.remove(at: at) }
        if ended || DeviceLock.isLocked { parts.removeAll { $0.words } }
        let lastFact = parts.lastIndex { !$0.words }
        var said: [String] = [], facts: [String] = []
        for (at, part) in parts.enumerated() {
            if part.words { said.append(part.text); continue }
            facts.append(part.text)
            if at + 1 < parts.count && !parts[at + 1].words { continue }
            let all = facts.joined(separator: "; ")
            said.append(all.prefix(1).uppercased() + all.dropFirst() + (at == lastFact ? ", master." : "."))
            facts = []
        }
        if hidden { said.append("The rest waits until you unlock your iPhone.") }
        if ended { said += [blocked, "I've stopped there."].compactMap { $0 } }
        return AgentOutcome(text: said.isEmpty ? "Very good, master." : said.joined(separator: " "), actions: ended ? [] : opens.map { [$0] } ?? [])
    }

    private func perform(_ step: RoutineStep, _ kind: StepKind, opens: inout PendingAction?) async -> Result {
        let a = step.args
        // A Clock helper shortcut makes a timer or alarm open another app too.
        let helper = ["set_timer": "timer", "set_alarm": "alarm"][step.tool]
        // Locked, Tools leaves the helper alone and sets Alfred's own notification.
        let queues = kind.opens || !DeviceLock.isLocked && Settings.shared.helpers.contains { h in helper.map(h.name.lowercased().contains) ?? false }
        if queues && opens != nil { return .failed("I can open only one thing in a routine") }
        if step.tool == "get_weather" && offline() { return .failed("I need the internet for the weather") }
        // What he would have said to ask for this one thing, from the owner's own fixed values.
        let spoken: String
        switch step.tool {
        case "send_message": spoken = "text \(a["to"] ?? "")"
        case "send_email": spoken = "email \(a["to"] ?? "")"
        case "call": spoken = "call \(a["number"] ?? "")"
        case "run_shortcut": spoken = "run \(a["name"] ?? "")"
        default: spoken = ""
        }
        let session = ToolSession()
        session.locked = DeviceLock.isLocked
        session.onPhone = true
        if MemoryStore.shared.followsOthersWords {
            session.followsOutside = true
            session.outsideInHistory = true
        }
        let env = ToolEnv(userText: spoken, session: session)
        // In "Every time" the alarm tool asks by itself.
        if step.tool == "set_alarm" && a["ask"] == "yes" && Settings.shared.approvalMode == "smart" {
            guard !session.locked, Assistant.shared.canShowPrompt else { return .waiting(env.waitingLine) }
            let time = a["time"] ?? ""
            let backgrounds = Assistant.shared.backgroundCount
            if !(await Assistant.shared.requestConsent(title: "Set an alarm?", message: "Shall I set an alarm for \(time)?", approveTitle: "Set alarm",
                                                       phase: .approving, spokenYes: true, spoken: "Shall I set an alarm for \(time)?")) {
                // Leaving the app is not a no.
                if await Assistant.shared.leftScreen(since: backgrounds) { return .waiting(env.waitingLine) }
                return .no("no alarm")
            }
        }
        var args: [String: Any] = a
        let tomorrow = step.tool == "list_events" && a["day"] == "tomorrow"
        if step.tool == "list_events" { args = ["days": tomorrow ? "2" : "1"] }
        // The field says percent; the gate would take "1" for all of it.
        if step.tool == "set_brightness" { args["level"] = (a["level"] ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(["%"])) + "%" }
        // A bare time in a routine means the next time it comes round.
        if step.tool == "create_reminder", let due = a["due"], !due.contains("-"), let next = Tools.parseWhen(due, future: true) {
            let full = DateFormatter()
            full.locale = Locale(identifier: "en_US_POSIX")
            full.dateFormat = "yyyy-MM-dd'T'HH:mm"
            args["due"] = full.string(from: next.0)
        }
        let raw = await Tools.run(step.tool, args, env: env)
        if let action = env.actions.first {
            var stamped = ConsentPolicy.stamp(action, await env.facts(), mode: Settings.shared.approvalMode)
            // What sends something is shown every time.
            if ["send_message", "send_email", "call", "run_shortcut"].contains(action.tool) { stamped.preapproved = false }
            opens = stamped
            return .done(Self.ready(step))
        }
        let text = OfflineBrain.unwrap(raw)
        if env.failureCode == "needs_approval" { return .waiting(env.waitingLine) }
        if env.failureCode != nil || text == CalendarService.noAccess
            || ["Couldn't", "I couldn't", "I can only", "No flashlight", "The weather service", "Location is unavailable"].contains(where: text.hasPrefix) {
            return .failed(["consent_denied", "not_confirmed"].contains(env.failureCode ?? "") ? "I didn't \(kind.deed)" : "I couldn't \(kind.deed)")
        }
        return .done(Self.fact(step, text, tomorrow: tomorrow))
    }

    private static func ready(_ step: RoutineStep) -> String {
        switch step.tool {
        case "send_message": return "your message is ready for you to send"
        case "send_email": return "your email is ready for you to send"
        case "call": return "the call is ready"
        case "set_alarm", "set_timer", "run_shortcut": return "your shortcut is ready to run"
        case "directions": return "the directions are ready"
        case "play_music": return "the music is ready"
        default: return "the app is ready to open"
        }
    }

    /// One short piece of the summary.
    static func fact(_ step: RoutineStep, _ text: String, tomorrow: Bool = false, today: String = Date().formatted(date: .abbreviated, time: .omitted)) -> String {
        func listed(_ list: String, _ one: String, _ when: String = "", _ name: (String) -> String) -> String? {
            let names = list.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.map { name(String($0.dropFirst(2))) }
            guard !names.isEmpty else { return nil }
            let more = names.count > 3 ? " and \(names.count - 3) more" : ""
            return "\(names.count) \(one)\(names.count == 1 ? "" : "s")\(when): " + names.prefix(3).joined(separator: ", ") + more
        }
        switch step.tool {
        case "get_weather": return String((text.components(separatedBy: "\n").first ?? "").components(separatedBy: ", wind")[0].prefix(160))
        case "list_events":
            let day = tomorrow ? "tomorrow" : "today"
            let list = tomorrow ? OfflineBrain.onlyLater(text, today: today) : text
            return listed(list, "appointment", " " + day) { line in line.range(of: ": ").map { String(line[$0.upperBound...]) } ?? line }
                ?? "nothing on your calendar \(day)"
        case "list_reminders":
            return listed(text, "reminder") { $0.components(separatedBy: " (due ")[0] } ?? "no reminders due"
        case "device_status": return String(text.components(separatedBy: ", thermal")[0]).lowercased()
        // Without a helper shortcut it is only a notification, which silent mode keeps quiet.
        case "set_alarm": return "an alert is set for \(step.args["time"] ?? ""), though silent mode will keep it quiet"
        case "set_timer": return "a \(step.args["minutes"] ?? "")-minute timer is running"
        case "create_reminder": return "the reminder is added"
        case "flashlight", "set_brightness": return String(text.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        case "delete_reminder": return "the reminder is deleted"
        case "delete_event": return "the event is deleted"
        case "forget": return "the memory is deleted"
        default: return "done"
        }
    }

    static func stepLabel(_ step: RoutineStep, _ number: Int, of count: Int) -> String {
        let kind = StepKind.of(step.tool)
        let values = (kind?.fields ?? []).compactMap { f -> String? in
            guard let v = step.args[f.key], !v.isEmpty else { return nil }
            return "\(f.label): \(shown(v))"
        }
        return (["Step \(number) of \(count)", kind?.title ?? "Unknown step"] + values).joined(separator: ", ")
    }

    static func shown(_ option: String) -> String { ["true": "Yes", "false": "No", "yes": "Yes", "no": "No", "apple": "Apple Music", "spotify": "Spotify"][option] ?? option }
}

// MARK: - Settings screens
struct RoutinesView: View {
    @ObservedObject private var routines = Routines.shared
    @State private var problem = ""

    var body: some View {
        Form {
            if routines.unreadable {
                Section {
                    Text(Routines.unreadableLine)
                    Button("Start again") { Task { await routines.startAgain() } }.frame(minHeight: 44)
                }
            }
            Section {
                ForEach(routines.list) { r in
                    Toggle(isOn: Binding(get: { r.on }, set: { var new = r; new.on = $0; problem = routines.save(new) ?? "" })) {
                        Text(r.name)
                    }
                    .frame(minHeight: 44)
                    .accessibilityLabel("Routine \(r.name)")
                    NavigationLink("Edit \(r.name)") { RoutineEditor(draft: r) }.frame(minHeight: 44)
                    if r.on, let why = routines.clash(r) { Text(why).font(.footnote) }
                }
                if !routines.unreadable {
                    NavigationLink("New routine") { RoutineEditor(draft: Routine(name: "", steps: [], on: true)) }.frame(minHeight: 44)
                    NavigationLink("Teach Alfred") { LearnView() }.frame(minHeight: 44)
                }
            } footer: {
                Text(!problem.isEmpty ? problem : routines.silent ? Routines.silentLine
                     : "Say a routine's name, or “run my … routine”. Every step still asks you as it would by itself.")
            }
        }
        .eveningPage()
        .navigationTitle("Routines")
        .onAppear { if routines.unreadable { routines.load() } }
    }
}

struct RoutineEditor: View {
    @State var draft: Routine
    @State private var problem = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section("Sentence that starts it") {
                TextField("Name, like Good night", text: $draft.name).accessibilityLabel("Routine name")
            }
            Section {
                ForEach($draft.steps) { $step in row($step) }
                    .onMove { draft.steps.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { draft.steps.remove(atOffsets: $0) }
                if draft.steps.count < Routines.mostSteps {
                    Menu("Add a step") {
                        ForEach(StepKind.all, id: \.tool) { kind in
                            Button(kind.title) { draft.steps.append(kind.step()) }
                        }
                    }
                    .frame(minHeight: 44)
                }
            } header: {
                Text("Steps, in order")
            } footer: {
                Text("Up to eight. A step that opens another app is done last, and only one may. Use Edit to move or delete.")
            }
            Section {
                Toggle("Remind me at a time", isOn: Binding(get: { draft.minute != nil }, set: { draft.minute = $0 ? 7 * 60 : nil }))
                if draft.minute != nil {
                    DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                }
            } footer: {
                Text("You get a notification to tap. iPhone lets no app start by itself.")
            }
            Section {
                Button("Save") {
                    if let p = Routines.shared.save(draft) { show(p) } else { dismiss() }
                }
                .frame(minHeight: 44)
                Button("Try it now") {
                    show(Routines.problem(draft, others: []) ?? "")
                    if problem.isEmpty { Routines.shared.start(draft) }
                }
                .frame(minHeight: 44)
                .accessibilityHint("Runs these steps now, asking as usual")
                if Routines.shared.list.contains(where: { $0.id == draft.id }) {
                    Button("Delete routine", role: .destructive) {
                        Task {
                            await Routines.shared.delete(draft)
                            if !Routines.shared.list.contains(where: { $0.id == draft.id }) { dismiss() }
                        }
                    }
                    .frame(minHeight: 44)
                }
            } footer: {
                Text(problem)
            }
        }
        .eveningPage()
        .navigationTitle(draft.name.isEmpty ? "New routine" : draft.name)
        .toolbar { EditButton() }
    }

    /// The reason is written far from the button, so VoiceOver reads it out too.
    private func show(_ reason: String) {
        problem = reason
        if !reason.isEmpty { UIAccessibility.post(notification: .announcement, argument: reason) }
    }

    private var time: Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: (draft.minute ?? 0) / 60, minute: (draft.minute ?? 0) % 60, second: 0, of: Date()) ?? Date() },
                set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); draft.minute = (c.hour ?? 0) * 60 + (c.minute ?? 0) })
    }

    @ViewBuilder private func row(_ step: Binding<RoutineStep>) -> some View {
        let s = step.wrappedValue
        let number = (draft.steps.firstIndex { $0.id == s.id } ?? 0) + 1
        VStack(alignment: .leading) {
            Text("\(number). \(StepKind.of(s.tool)?.title ?? "Unknown step")").bold()
                .accessibilityLabel(Routines.stepLabel(s, number, of: draft.steps.count))
            ForEach(StepKind.of(s.tool)?.fields ?? [], id: \.key) { field in
                let value = Binding(get: { step.wrappedValue.args[field.key] ?? "" },
                                    set: { step.wrappedValue.args[field.key] = $0.isEmpty ? nil : $0 })
                if field.options.isEmpty {
                    TextField(field.label, text: value, axis: .vertical).frame(minHeight: 44).accessibilityLabel(field.label)
                } else {
                    Picker(field.label, selection: value) {
                        ForEach(field.options, id: \.self) { Text(Routines.shown($0)).tag($0) }
                    }
                    .frame(minHeight: 44)
                }
            }
        }
    }
}
