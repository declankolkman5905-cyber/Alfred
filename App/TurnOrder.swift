import Foundation

/// The rule: questions are answered one at a time, in the order they were asked, whether typed, spoken, asked through
/// Siri or by the app itself. The next one starts once the one before it is answered, that answer has been spoken and its
/// sheet is closed. Stop, Talk, a call or headphones pulled out end them all, and a new question never
/// waits for one that was ended. Background tasks run beside this line; only what they want approved waits for it.
@MainActor final class QuestionLine {
    /// The question whose work this is.
    @TaskLocal static var asking: Int?

    private var open: [(id: Int, task: Task<Void, Never>)] = []
    private var lastID = 0
    private var silentUpTo = 0

    var isIdle: Bool { open.isEmpty }
    func holds(_ id: Int) -> Bool { open.contains { $0.id == id } }

    @discardableResult
    func add(_ work: @escaping @MainActor (Int) async -> Void) -> Task<Void, Never> {
        lastID += 1
        let id = lastID, before = open.last?.task
        let task = Task { @MainActor [weak self] in
            await before?.value
            if !Task.isCancelled { await Self.$asking.withValue(id) { await work(id) } }
            self?.done(id)
        }
        open.append((id, task))
        return task
    }

    /// Answered: what follows (speech, an action) no longer counts as work.
    func done(_ id: Int) { open.removeAll { $0.id == id } }

    /// Cancels every question and returns how many there were.
    func endAll() -> Int {
        let n = open.count
        open.forEach { $0.task.cancel() }
        open = []
        return n
    }

    /// The questions asked so far are answered in writing only.
    func silence() { silentUpTo = lastID }
    func speaks(_ id: Int) -> Bool { id > silentUpTo }
}

/// What one request has done so far, so the AI can't do the same thing twice in it, and so Alfred can say after a Stop
/// what was already done. Holds texts only as long as the request; `said` names no values.
final class DoneActs {
    /// The request being answered; a ToolSession made for it shares this record.
    @TaskLocal static var current: DoneActs?

    private static let words = [
        "set_timer": "set the timer", "set_alarm": "set the alarm", "cancel_timer": "cancelled what you asked", "create_reminder": "made the reminder", "create_event": "made the event",
        "complete_reminder": "ticked off the reminder", "change_reminder": "changed the reminder", "delete_reminder": "deleted the reminder",
        "change_event": "changed the event", "delete_event": "deleted the event", "remember": "saved the memory", "forget": "deleted the memory",
        "save_note": "saved the note", "copy_to_clipboard": "copied the text", "flashlight": "switched the flashlight",
        "set_brightness": "changed the brightness", "deep_research": "finished the research", "run_agent": "run the custom agent",
        "share_screen": "opened the sharing sheet", "stop_sharing": "stopped the sharing", "start_pilot": "opened the pilot"
    ]
    /// These only get something ready; nothing has happened until it opens.
    private static let prepares: Set<String> = ["send_message", "send_email", "call", "open_app", "open_url", "directions", "play_music", "run_shortcut"]

    private let lock = NSLock()
    private var results: [String: (text: String, code: String?)] = [:]
    private var done: [String] = []
    private var running = 0
    /// Set when a tool brought in other people's words.
    var sawOthersWords = false

    private static func key(_ tool: String, _ args: [String: Any]) -> String? {
        // Looking something up again harms nobody; of the web tools only a refusal is kept (`end`).
        guard words[tool] != nil || prepares.contains(tool) || ModelChoice.webOnly.contains(tool) else { return nil }
        let values = args.mapValues { "\($0)".trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.value.isEmpty }
        return "\(tool) \(values.sorted { $0.key < $1.key }.map { [$0.key, $0.value] })"
    }

    /// The first result, if this request has already made the same call.
    func earlier(_ tool: String, _ args: [String: Any]) -> (text: String, code: String?)? {
        guard let key = Self.key(tool, args) else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard let first = results[key] else { return nil }
        return first.code != nil ? first : ("The same call was made before in this request, so it was not run again. It counts once. Its result was: " + first.text, nil)
    }

    func begin(_ tool: String) {
        lock.lock(); defer { lock.unlock() }
        if Self.words[tool] != nil { running += 1 }
    }

    /// `acted`: it got past every approval. `queued`: it waits for the end of the turn, so it isn't done.
    func end(_ tool: String, _ args: [String: Any], result: String, code: String?, acted: Bool, queued: Bool) {
        lock.lock(); defer { lock.unlock() }
        if Self.words[tool] != nil { running -= 1 }
        // After any other failure, or when there was nothing to do, the same call may be tried again.
        let refused = !acted && (code == "consent_denied" || code == "not_confirmed")
        if let key = Self.key(tool, args), refused || (code == nil && (acted || queued)) { results[key] = (result, code) }
        if code == nil, acted, let word = Self.words[tool], !done.contains(word) { done.append(word) }
    }

    var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return done.isEmpty }

    /// For the owner, once the request was stopped.
    var said: String {
        lock.lock(); defer { lock.unlock() }
        let still = running > 0 ? " One step was still finishing." : ""
        if done.isEmpty { return running > 0 ? "I had finished nothing yet, master, but one step was still under way." : "I had changed nothing yet, master." }
        return "Before I was stopped I had " + done.joined(separator: " and ") + ", master." + still
    }
}

extension Assistant {
    private static let stopWords: Set<String> = ["stop", "cancel", "never mind", "nevermind", "that's enough", "thats enough", "that is enough", "enough"]
    /// These may also be about something else, so they mean "stop" only while he works or speaks.
    private static let stopWordsAtWork: Set<String> = ["stop that", "stop it", "cancel that", "cancel it", "forget it", "stop talking", "stop now"]

    /// `t` as nameless() leaves it. Only the whole sentence counts: "don't stop" is something else.
    static func meansStop(_ t: String, atWork: Bool = false) -> Bool { stopWords.contains(t) || (atWork && stopWordsAtWork.contains(t)) }

    /// "What did you do?", after a Stop.
    static func asksWhatWasDone(_ t: String) -> Bool {
        t.range(of: "^(so )?what (did you|have you|had you|was|were you) (already )?(do|done|doing|finish|finished)( already| so far| before i stopped you)?$", options: .regularExpression) != nil
    }
}
