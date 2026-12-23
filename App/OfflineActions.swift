import Foundation
import SwiftUI

/// Acts on what OfflineParser understood, when no AI can answer. Everything goes through Tools.run or the
/// same consent sheet, with the owner's own words.
@MainActor final class OfflineBrain {
    static let shared = OfflineBrain()
    var offline: () -> Bool = { NetMonitor.shared.status == "offline" }
    /// A question Alfred offered to keep, and one he asked back: each lasts one turn.
    private var offered: (question: String, at: Date)?
    private var asked: (stem: String, at: Date)?
    private var following: String?
    /// These words answer what he asked back.
    var awaitsAnswer: Bool { following != nil }
    private var keptTold = false

    static let cannot = "Without internet I can do timers, reminders, your day, calls, sums and units, master. Shall I keep it for when we are connected again?"
    static let cannotNow = "On my own I can still do timers, reminders, sums and units, master. Shall I keep it for later?"

    /// Every turn passes here first. Not nil when it answered the offer to keep a question.
    func answerOffer(_ text: String) -> String? {
        let fresh = { (at: Date) in Date().timeIntervalSince(at) < 120 }
        following = asked.flatMap { fresh($0.at) ? $0.stem : nil }
        asked = nil
        let plain = Self.plain(text)
        // "Stop" and "cancel" go on to do what they always do.
        let no = ["no", "no thank you", "don't", "do not", "forget it", "forget that", "leave it", "cancel that", "cancel it", "nothing"].contains(plain)
        guard let o = offered else {
            guard no, following != nil else { return nil }
            following = nil
            return "Very good, master."
        }
        offered = nil
        guard fresh(o.at) else { return nil }
        if Assistant.spokenAnswer(text) == true || Self.agreed.contains(plain) {
            if DeviceLock.isLocked { return DeviceLock.line }
            return KeptQuestions.shared.add(o.question) ? "Kept, master. You'll find it under Memory."
                : "I already keep ten questions, master. Delete one under Memory first."
        }
        return no ? "Very good, master." : nil
    }

    private static let agreed = ["yes", "yes please", "sure", "yeah", "yep", "ok", "okay", "keep it", "keep that", "yes keep it", "please keep it"]
    private static func plain(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    private static let everydayTools: Set<String> = ["set_timer", "set_alarm", "create_reminder", "flashlight", "open_app"]

    /// Everyday things he understands wholly: done on the iPhone first, at once and for nothing, with internet too.
    /// Anything less clear, and everything while he teaches or quizzes, goes on to the AI.
    func everyday(_ text: String) async -> AgentOutcome? {
        guard !awaitsAnswer, !Tutor.shared.on else { return nil }
        let (what, words) = intent(text)
        switch what {
        case .leave(let about, let way, let remind): return await leave(about, way, remind, env(words))
        case .say, .coin, .dice, .battery, .alarms, .cancelAlarm, .agenda, .evening, .reminders: break
        case .tool(let name, _): guard Self.everydayTools.contains(name) else { return nil }
        default: return nil
        }
        return await handle(text, problem: nil)
    }

    /// No app may open another one on a locked iPhone, and Spotify's rules let no other assistant play by voice. Siri may do both.
    private func siriPlays(_ text: String) -> String? {
        guard DeviceLock.isLocked, !awaitsAnswer, !Tutor.shared.quizzing else { return nil }
        let words = OfflineParser.lead(text, Settings.shared.wakeList + [Settings.shared.name.lowercased()])
        guard let m = OfflineParser.matches("(?:play|put on) (?:me )?(?:some )?(.+?)(?: (?:on|in|with|from|using) (spotify|apple music))?(?:,? (?:please|for me|now))*", words),
              OfflineParser.matches("(?:(?:a|the|another) )?(?:game|games|chess|checkers|quiz|video|movie|next|previous)\\b.*|(?:it|that|this)(?: again)?", m[1]) == nil
        else { return nil }
        let app = m[2].lowercased() == "apple music" ? "Apple Music" : "Spotify"
        return "I can't open \(app) while your iPhone is locked, master. Say: Hey Siri, play \(m[1]) on \(app)."
    }

    /// His own brain first, then `ai` while there is internet and a usable service.
    func turn(_ text: String, photo: Bool, ai: () async throws -> AgentOutcome) async throws -> AgentOutcome {
        if !photo, let line = siriPlays(text) { return AgentOutcome(text: line, actions: []) }
        var problem: String?
        if !offline() {
            if !photo, let own = await everyday(text) { return own }
            do {
                let out = try await ai()
                try Task.checkCancellation()   // stopped: nobody hears this answer
                // A kept question leaves the list only once a service has answered it.
                if out.service != nil { KeptQuestions.shared.answered(text) }
                return out
            }
            // Agent.run only throws before any tool has run, so nothing is done twice.
            catch let e as JarvisError where Self.aiIsOut(e) { problem = e.message }
        }
        try Task.checkCancellation()
        if photo { return AgentOutcome(text: (problem.map { $0 + " " } ?? "") + "I can't look at pictures on my own, master.", actions: []) }
        return await handle(text, problem: problem)
    }

    static func aiIsOut(_ e: JarvisError) -> Bool {
        e.out || (e.why != nil && e.why != Net.tooSlow && e.why != "gave an empty answer")
    }

    private func intent(_ text: String) -> (OfflineIntent, String) {
        let names = Settings.shared.wakeList + [Settings.shared.name.lowercased()]
        func read(_ s: String) -> OfflineIntent { OfflineParser.parse(s, names: names) }
        let alone = read(text)
        guard let stem = following else { return (alone, text) }
        // What he was asked to write is taken as it comes, "don't wait up" too.
        if stem.hasPrefix("text "), stem.hasSuffix(" saying") {
            return (.contact(.text, name: String(stem.dropFirst(5).dropLast(7)), body: text), "\(stem) \(text)")
        }
        if alone == .nothing { return (alone, text) }
        func question(_ what: OfflineIntent) -> String? {
            if case .ask(let q, _) = what { return q }
            return nil
        }
        // The answer to what he asked back completes the sentence, or brings it a step nearer.
        var nearer: (OfflineIntent, String)?
        for whole in ["\(stem) \(text)", "\(stem) at \(text)"] {
            let joined = read(whole)
            switch joined {
            case .unknown, .two, .nothing: continue
            case .ask(let next, _):
                if nearer == nil, next != question(read(stem)) || OfflineParser.isDay(text) { nearer = (joined, whole) }
            default: return (joined, whole)
            }
        }
        return nearer ?? (alone, text)
    }

    /// Alfred's own timers, which no AI can see or stop: told and cancelled here with internet too. A name he has no timer
    /// by, or "how long is left" with no timer running or named, may be about something else and goes on.
    func ownTimer(_ text: String) async -> AgentOutcome? {
        guard !awaitsAnswer else { return nil }
        let (what, words) = intent(text)
        let running = OfflineTimers.running()
        switch what {
        case .cancelTimer(let label, _):
            if let label, !running.contains(where: { $0.label.lowercased() == label }) { return nil }
        case .timeLeft:
            guard !running.isEmpty || words.lowercased().contains("timer") else { return nil }
        default: return nil
        }
        return await handle(text, problem: nil)
    }

    func handle(_ text: String, problem: String?) async -> AgentOutcome {
        let (what, words) = intent(text)
        func say(_ line: String) -> AgentOutcome { AgentOutcome(text: line, actions: []) }
        switch what {
        case .unknown:
            // A bare "yes" or "ok" is no question worth keeping.
            if Self.agreed.contains(Self.plain(text)) { return say("Very good, master.") }
            offered = (text, Date())
            return say(problem.map { $0 + " " + Self.cannotNow } ?? Self.cannot)
        case .say(let line): return say(line)
        case .nothing: return say("Very good, master. I'll leave it.")
        case .two: return say("One thing at a time, master. Say them one at a time.")
        case .ask(let question, let stem):
            asked = (stem, Date())
            return say(question)
        case .coin: return say(Bool.random() ? "Heads, master." : "Tails, master.")
        case .dice(let count, let sides):
            let rolls = (0..<count).map { _ in Int.random(in: 1...sides) }
            return say(rolls.map(String.init).joined(separator: " and ") + ", master.")
        case .repeatLast:
            if DeviceLock.isLocked { return say(DeviceLock.line) }
            let last = Assistant.shared.log.last { $0.who == Settings.shared.name }?.text
            return say(last ?? "I haven't said anything yet, master.")
        case .listKept:
            if DeviceLock.isLocked { return say(DeviceLock.line) }
            let all = KeptQuestions.shared.items
            return say(all.isEmpty ? "I'm keeping no questions, master." : "I kept these, master: " + all.map(\.text).joined(separator: "; ") + ".")
        case .timeLeft: return say(OfflineTimers.left(names: !DeviceLock.isLocked))
        case .alarms(let tomorrow): return say(OfflineTimers.set(names: !DeviceLock.isLocked, tomorrow: tomorrow))
        case .cancelAlarm(let label, let time, let all): return say(await cancelTimer(label, all, alarm: true, time: time))
        case .cancelTimer(let label, let all): return say(await cancelTimer(label, all))
        case .memories: return say(await memories(env(words)))
        case .battery:
            let env = env(words)
            let line = await Tools.run("device_status", [:], env: env)
            if env.failureCode != nil { return say(line) }
            let battery = Self.unwrap(line).components(separatedBy: ", thermal")[0]
            return say(battery + ", master.")
        case .agenda(let tomorrow): return say(await agenda(tomorrow, env(words)))
        case .evening: return say(await evening(env(words)))
        case .leave(let about, let way, let remind):
            return await leave(about, way, remind, env(words)) ?? say("I see no “\(about ?? "")” with a place in the next day, master. Put the place in Calendar and I can work it out.")
        case .reminders(let all):
            return say(await read("list_reminders", ["scope": all ? "all" : "today"], env(words)))
        case .tool(let name, let args):
            let env = env(words)
            let line = await Tools.run(name, args, env: env)
            return await finish(env, line, at: args["time"])
        case .contact(let way, let name, let body):
            return await reach(way, name, body, env(words))
        }
    }

    /// The same facts the AI path starts from: a lock, and whether the last answer carried others' words.
    private func env(_ words: String) -> ToolEnv {
        let session = ToolSession()
        session.locked = DeviceLock.isLocked
        session.onPhone = true
        if MemoryStore.shared.followsOthersWords {
            session.followsOutside = true
            session.outsideInHistory = true
        }
        return ToolEnv(userText: words, session: session)
    }

    /// A queued phone action is stamped by the same policy as the AI's, and Alfred's own line replaces the model's note.
    private func finish(_ env: ToolEnv, _ line: String, at: String? = nil) async -> AgentOutcome {
        guard let action = env.actions.first else {
            // These two refusals are worded for the model, not for the owner.
            let contact = ["call", "send_message"].contains(env.tool) && ["bad_input", "not_asked"].contains(env.failureCode ?? "")
            return AgentOutcome(text: contact ? "I couldn't prepare that one, master." : line, actions: [])
        }
        let facts = await env.facts()
        let said: String
        switch action.tool {
        case "send_message": said = "Your message is ready, master. You press Send."
        case "call": said = "I have the call ready, master."
        case "set_timer": said = "Your shortcut will see to it, master."
        // He may have chosen between morning and evening, so he says which.
        case "set_alarm":
            let time = at.flatMap { Tools.parseWhen($0)?.0.formatted(date: .omitted, time: .shortened) }
            said = "Your shortcut will set it\(time.map { " for " + $0 } ?? ""), master."
        default: said = "Very good, master."
        }
        return AgentOutcome(text: said, actions: env.actions.map { ConsentPolicy.stamp($0, facts, mode: Settings.shared.approvalMode) })
    }

    /// The text inside Tools.untrusted's block; a refusal has none.
    static func unwrap(_ result: String) -> String {
        guard result.hasPrefix("<untrusted"), let from = result.firstIndex(of: "\n"),
              let to = result.range(of: "\n</untrusted>", options: .backwards), from < to.lowerBound else { return result }
        return String(result[result.index(after: from)..<to.lowerBound])
    }

    private func read(_ tool: String, _ args: [String: Any], _ env: ToolEnv) async -> String {
        Self.short(Self.unwrap(await Tools.run(tool, args, env: env)))
    }

    static func short(_ list: String) -> String {
        let lines = list.components(separatedBy: "\n")
        return lines.count <= 8 ? list : lines.prefix(8).joined(separator: "\n") + "\nAnd \(lines.count - 8) more."
    }

    /// Tomorrow's list drops what starts today; what began earlier and still runs stays.
    static func onlyLater(_ list: String, today: String) -> String {
        guard list.hasPrefix("- ") else { return list }
        let later = list.components(separatedBy: "\n").filter { !$0.hasPrefix("- \(today)") }
        return later.isEmpty ? "I see nothing new starting tomorrow, master." : later.joined(separator: "\n")
    }

    /// A locked iPhone hears only the calendar's refusal: what was done today is private too.
    private func evening(_ env: ToolEnv) async -> String {
        let log = DeviceLock.isLocked ? nil : await ActionLogStore.shared.snapshot()
        let tomorrow = await agenda(true, env)
        guard let log, !DeviceLock.isLocked else { return tomorrow }
        return EveningReport.today(log) + "\n" + (env.failureCode == nil && tomorrow.hasPrefix("- ") ? "Tomorrow:\n" : "") + tomorrow
    }

    private func agenda(_ tomorrow: Bool, _ env: ToolEnv) async -> String {
        var events = Self.unwrap(await Tools.run("list_events", ["days": tomorrow ? "2" : "1"], env: env))
        if env.failureCode != nil { return events }
        if tomorrow { return Self.short(Self.onlyLater(events, today: Date().formatted(date: .abbreviated, time: .omitted))) }
        events = Self.short(events)
        return events + "\n" + (await read("list_reminders", ["scope": "today"], env))
    }

    /// "The airport" may be a trip that is in no calendar.
    static func leavesToAI(_ about: String?, _ visits: [LeaveTime.Visit], now: Date = Date()) -> Bool {
        about != nil && LeaveTime.pick(visits, about: about, now: now) == nil
    }

    /// nil when what the owner named is not in the calendar: the AI may know more.
    private func leave(_ about: String?, _ way: LeaveTime.Way, _ remind: Bool, _ env: ToolEnv) async -> AgentOutcome? {
        func say(_ line: String) -> AgentOutcome { AgentOutcome(text: line, actions: []) }
        // On a locked iPhone this says so and reads nothing.
        let allowed = await Tools.askRead(env, tool: "list_events", scope: ReadConsentScope.calendar(days: 1), "Read your calendar?",
                                          "Alfred will look for your next appointment. Apple Maps gets its place and where you are, for the travel time.", approve: "Read calendar")
        let visits = allowed ? await CalendarService.visits() : nil
        ActionLogStore.shared.record(tool: "list_events", outcome: visits != nil ? .done : allowed ? .failed : env.failureCode == "needs_approval" ? .waited : .declined,
                                     code: visits != nil ? "ok" : allowed ? "no_access" : env.failureCode == "needs_approval" ? "needs_approval" : "consent_denied")
        guard allowed else { return say(env.failureCode == "needs_approval" ? env.waitingLine : "Very good, master. I'll leave your calendar alone.") }
        guard let visits else { return say(AgendaBrief.noAccess) }
        if Self.leavesToAI(about, visits) { return nil }
        let answer = await LeaveTime.plan(visits, about: about, way: way)
        guard remind, let at = answer.leaveAt, !Task.isCancelled else { return say(answer.say) }
        let line = await Tools.run("set_alarm", ["time": LeaveTime.stamp(at), "label": "Time to leave"], env: env)
        if env.failureCode != nil || !env.actions.isEmpty { return await finish(env, line, at: LeaveTime.stamp(at)) }
        return say("An alert is set for \(LeaveTime.clock(at)), master, though silent mode keeps it quiet. \(answer.facts) The traffic may change.")
    }

    private func memories(_ env: ToolEnv) async -> String {
        let allowed = await Tools.askRead(env, tool: "search_memory", scope: "memory", "Read your memories to you?",
                                          "Alfred will read what he has saved about you. " + Words.staysHere("It stays on this iPhone."), approve: "Read memories")
        ActionLogStore.shared.record(tool: "search_memory", outcome: allowed ? .done : env.failureCode == "needs_approval" ? .waited : .declined,
                                     code: allowed ? "ok" : env.failureCode == "needs_approval" ? "needs_approval" : "consent_denied")
        guard allowed else { return env.failureCode == "needs_approval" ? env.waitingLine : "I'll keep them to myself, master." }
        let facts = MemoryStore.shared.facts
        if facts.isEmpty { return "I have nothing saved about you yet, master." }
        let latest = facts.suffix(5).reversed().map(\.text).joined(separator: "; ")
        return facts.count <= 5 ? "I remember this, master: \(latest)." : "I remember \(facts.count) things, master. The latest: \(latest)."
    }

    /// The one number to use for a contact, from ContactsService's lines; otherwise what to tell the owner.
    static func number(in list: String, for name: String) -> (number: String?, say: String) {
        let hits = list.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }
        guard let hit = hits.first else {
            return (nil, list.hasPrefix("No contact") ? "I found nobody called \(name), master." : list)
        }
        guard hits.count == 1 else { return (nil, "I found more than one \(name), master. Say the full name.") }
        let phones = hit.components(separatedBy: "; email ")[0].components(separatedBy: ", ").compactMap { part -> (label: String, number: String)? in
            guard let colon = part.range(of: ": ", options: .backwards),
                  let n = ActionGate.dialString(String(part[colon.upperBound...])) else { return nil }
            return (part[..<colon.lowerBound].lowercased(), n)
        }
        let mobiles = phones.filter { $0.label.hasSuffix("mobile") || $0.label.hasSuffix("iphone") }
        if let one = mobiles.count == 1 ? mobiles.first : phones.count == 1 ? phones.first : nil { return (one.number, "") }
        return (nil, phones.isEmpty ? "I have no number for \(name), master." : "\(name) has several numbers, master. I can't tell which without internet.")
    }

    private func reach(_ way: OfflineIntent.Reach, _ name: String, _ body: String, _ env: ToolEnv) async -> AgentOutcome {
        var number = name
        if name.contains(where: \.isLetter) {
            let found = await Tools.run("find_contact", ["name": name], env: env)
            if env.failureCode != nil { return AgentOutcome(text: found, actions: []) }
            let choice = Self.number(in: Self.unwrap(found), for: name)
            guard let n = choice.number else { return AgentOutcome(text: choice.say, actions: []) }
            number = n
        }
        let line = way == .text
            ? await Tools.run("send_message", ["to": number, "body": body], env: env)
            : await Tools.run("call", ["number": number, "type": way == .facetime ? "facetime" : "phone"], env: env)
        return await finish(env, line)
    }

    /// Cancelling deletes something of the owner's, so it always asks, whatever the setting. For timers and alarms alike.
    private func cancelTimer(_ label: String?, _ all: Bool, alarm: Bool = false, time: String? = nil) async -> String {
        if DeviceLock.isLocked { return DeviceLock.line }
        let chosen: [OfflineTimers.Running]
        switch OfflineTimers.choose(alarm: alarm, label: label, time: time, all: all) {
        case .these(let these): chosen = these
        case .none(let line), .several(let line): return line
        }
        guard Assistant.shared.canShowPrompt else { return "I need you to open Alfred to approve that, master." }
        let noun = alarm ? "alarm" : "timer"
        let list = chosen.map { OfflineTimers.line($0) }.joined(separator: "\n")
        let trips = Assistant.shared.backgroundCount
        let yes = await Assistant.shared.requestConsent(title: chosen.count == 1 ? "Cancel this \(noun)?" : "Cancel these \(noun)s?",
                                                        message: list, approveTitle: "Cancel \(noun)", phase: .approving, spokenYes: true,
                                                        spoken: OfflineTimers.question(chosen))
        var left = false
        if !yes { left = await Assistant.shared.leftScreen(since: trips) }   // leaving Alfred is not a no
        ActionLogStore.shared.record(tool: "cancel_timer", outcome: yes ? .done : left ? .waited : .declined,
                                     code: yes ? "ok" : left ? "needs_approval" : "consent_denied")
        guard yes else { return left ? "I need you to open Alfred to approve that, master." : "The \(noun) stays, master. You didn't approve it." }
        for timer in chosen { await OfflineTimers.cancel(timer) }
        UndoStack.shared.keep(.stopped(chosen))
        return "\(noun.capitalized)\(chosen.count == 1 ? "" : "s") cancelled, master."
    }

    // MARK: kept questions
    /// Told once per connection, never asked by himself.
    func connectionChanged() {
        if offline() { keptTold = false; return }
        let n = KeptQuestions.shared.items.count
        guard !keptTold, n > 0, !DeviceLock.isLocked else { return }
        keptTold = true
        Assistant.shared.tell("I kept \(n == 1 ? "a question" : "\(n) questions") for you, master. Ask from Memory when you wish.")
    }
}

extension MemoryStore {
    /// Whether the answer before this request counts as other people's words for the service that answers as a rule,
    /// judged as the AI path does: a harmless answer of the small local AI in between neither counts nor ends it.
    var followsOthersWords: Bool {
        sessionTurns().last { $0.local != true || $0.carriesOthersWords }?.isOutside(for: Settings.shared.provider) == true
    }
}

/// The timers set_timer and the alarms set_alarm started as notifications, so they can be told and cancelled.
enum OfflineTimers {
    /// `alarm` is missing in what an older version saved: those are timers. `end` is when it rings.
    struct Running: Codable, Equatable {
        var id: String; var label: String; var end: Date; var alarm: Bool?
        var isAlarm: Bool { alarm == true }
    }
    private static let key = "runningTimers"

    private static func both(_ now: Date = Date()) -> [Running] {
        let data = UserDefaults.standard.data(forKey: key) ?? Data()
        return ((try? JSONDecoder().decode([Running].self, from: data)) ?? []).filter { $0.end > now }
    }
    /// Timers only.
    static func running(now: Date = Date()) -> [Running] { both(now).filter { !$0.isAlarm } }
    /// Soonest first.
    static func alarms(now: Date = Date()) -> [Running] { both(now).filter(\.isAlarm).sorted { $0.end < $1.end } }
    private static func save(_ all: [Running]) { UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: key) }

    /// A label is the owner's words: it goes once the time has passed.
    static func prune() { if UserDefaults.standard.data(forKey: key) != nil { save(both()) } }
    static func forgetAll() { UserDefaults.standard.removeObject(forKey: key) }

    /// Returns the id to give the notification.
    static func add(label: String, end: Date, id: String = "timer-" + UUID().uuidString, alarm: Bool = false) -> String {
        save(both() + [Running(id: id, label: label, end: end, alarm: alarm ? true : nil)])
        return id
    }

    static func cancel(_ timer: Running) async {
        Notify.cancel(timer.id)
        save(both().filter { $0.id != timer.id })
        if !timer.isAlarm { await LiveTimer.end(at: timer.end) }
    }

    /// "7:00 AM", with the day when it isn't today.
    static func clock(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened), calendar = Calendar.current
        if calendar.isDateInToday(date) { return time }
        if calendar.isDateInTomorrow(date) { return time + " tomorrow" }
        return time + " on " + date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    /// What an alarm's notification says, set the first time or again.
    static func notice(_ label: String, at date: Date) -> (title: String, body: String) {
        ("⏰ \(label)", "It's \(date.formatted(date: .omitted, time: .shortened)).")
    }

    /// One line of a sheet or a list.
    static func line(_ t: Running) -> String {
        t.isAlarm ? "\(t.label), at \(clock(t.end))" : "\(t.label), ending \(t.end.formatted(date: .omitted, time: .shortened))"
    }

    /// The alarms, as Alfred says them. `names` as in `left`.
    static func set(names: Bool = true, tomorrow: Bool = false) -> String {
        let every = alarms()
        let told = tomorrow ? every.filter { Calendar.current.isDateInTomorrow($0.end) } : every
        let elsewhere = "A Clock alarm is changed in Clock."
        if told.isEmpty { return "I have no alarm of mine set\(tomorrow ? " for tomorrow" : ""), master. \(elsewhere)" }
        let list = told.map { names && $0.label != "Alarm" ? "\($0.label) at \(clock($0.end))" : clock($0.end) }.joined(separator: "; ")
        let helper = Settings.shared.helpers.contains { $0.name.lowercased().contains("alarm") }
        return "\(told.count) alarm\(told.count == 1 ? "" : "s"): \(list), master." + (helper ? " " + elsewhere : "")
    }

    enum Choice {
        case these([Running])
        /// Nothing is cancelled, and the line says why. `several`'s line names them.
        case none(String), several(String)
    }

    /// The question as he asks it aloud. A spoken yes counts, so it names what goes: the owner may not look at the sheet.
    static func question(_ these: [Running]) -> String {
        let told = these.prefix(3).map { line($0) }.joined(separator: "; ") + (these.count > 3 ? "; and \(these.count - 3) more" : "")
        return these.count == 1 ? "Cancel \(told)?" : "Cancel all \(these.count): \(told)?"
    }

    /// Which to cancel. A time said without morning or evening means both.
    static func choose(alarm: Bool, label: String?, time: String?, all: Bool) -> Choice {
        let noun = alarm ? "alarm" : "timer"
        let kind = alarm ? alarms() : running()
        if kind.isEmpty {
            return .none(alarm ? "I have no alarm of mine set, master. A Clock alarm is changed in Clock."
                               : "I have no timer of mine running, master. A Clock timer is cancelled in Clock.")
        }
        var chosen = kind
        if let label { chosen = chosen.filter { $0.label.lowercased() == label.lowercased() } }
        if chosen.isEmpty { return .none("I have no \(noun) by that name, master.") }
        if let time {
            guard let meant = OfflineParser.moment(time) else { return .none("I couldn't tell which time you meant, master, so I've cancelled nothing.") }
            chosen = chosen.filter { meant($0.end) }
            if chosen.isEmpty { return .none("I have no \(noun) at that time, master.") }
        }
        if chosen.count > 1 && !all {
            return .several("You have \(chosen.count) \(noun)s like that, master: \(chosen.map { line($0) }.joined(separator: "; ")). Which one? Or say “cancel all \(noun)s”.")
        }
        return .these(chosen)
    }

    /// `names`: a label can be private ("clinic"), so a locked iPhone tells only the times.
    static func left(now: Date = Date(), names: Bool = true) -> String {
        let all = running(now: now)
        if all.isEmpty { return "I have no timer of mine running, master." }
        return all.map { t in
            let s = max(1, Int(t.end.timeIntervalSince(now).rounded(.up)))
            let parts = [(s / 3600, "hour"), (s / 60 % 60, "minute"), (s % 60, "second")].filter { $0.0 > 0 }
                .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }.joined(separator: " ")
            return "\(names ? t.label : TimerWords.lockScreen): \(parts) left"
        }.joined(separator: "; ") + ", master."
    }
}

struct KeptQuestion: Codable, Identifiable, Equatable { var id = UUID(); var text: String }

/// Questions waiting for the AI: at most ten, on this iPhone only, like the history.
final class KeptQuestions: ObservableObject {
    static let shared = KeptQuestions()
    static let most = 10
    private static let file = "kept.json"
    @Published private(set) var items: [KeptQuestion] = []
    private var unread = false
    init() { reload() }
    func reload() {
        let l = Files.load(Self.file, as: [KeptQuestion].self)
        if l.unread {
            if !unread { items = [] }
            unread = true
            return
        }
        let held = unread ? items : []
        items = (l.value ?? []) + held
        unread = false
        if !held.isEmpty { save() }
    }
    func refresh() { if unread { reload() } }
    private func save() { if !unread { Files.write(Self.file, items) } }

    /// False when the list is full; nothing of the owner's is dropped to make room.
    func add(_ text: String) -> Bool {
        if unread { reload() }
        if items.contains(where: { $0.text == text }) { return true }
        guard items.count < Self.most else { return false }
        items.append(KeptQuestion(text: String(text.prefix(800))))
        save()
        return true
    }
    func answered(_ text: String) { remove(Set(items.filter { $0.text == text }.map(\.id))) }
    func remove(_ gone: Set<UUID>) {
        if unread { reload() }
        items.removeAll { gone.contains($0.id) }
        save()
    }
}

/// In the Memory tab: tap to ask now, swipe to delete.
struct KeptQuestionsSection: View {
    @ObservedObject private var kept = KeptQuestions.shared

    var body: some View {
        if !kept.items.isEmpty {
            Section("Kept for later") {
                ForEach(kept.items) { q in
                    Button {
                        Assistant.shared.askFromAnotherTab(q.text)
                    } label: {
                        Text(q.text).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .accessibilityHint("Asks it now")
                }
                .onDelete { offsets in kept.remove(Set(offsets.map { kept.items[$0].id })) }
            }
        }
    }
}
