import Foundation
import SwiftUI

/// "Alfred, learn this": the owner says a name and its steps in one sentence.
/// A lesson is saved as a normal Routine, so it runs through the same gate, the same file,
/// the same Stop handling and the same summary as a routine written in Settings.
/// The text work lives in LearnParser and needs nothing but Foundation.
enum LearnParser {
    enum Result {
        case lesson(name: String, steps: [RoutineStep])
        case problem(String)
    }

    static let howLine = "Say it like this, master: learn this: Friday tidy up = say time to tidy; turn on the flashlight; set a timer for 10 minutes."

    /// nil when the words are not a "learn this" sentence at all.
    static func parse(_ text: String) -> Result? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = g(#"^(?:(?:hey|ok|okay)[,\s]+)?(?:(?:alfred|jarvis|ultron)\b[\s,.:;!\-]*)?learn this\b[\s,.:;\-]*(.*)$"#, raw) else { return nil }
        let body = c[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return .problem(howLine) }
        // "=" first, so a time in the name ("7:30 wake up = say hi") is not cut at the colon.
        let sep = g(#"^(.+?)\s*=\s*(.+)$"#, body) ?? g(#"^(.+?)\s*(?::|\bmeans\b)\s*(.+)$"#, body)
        guard let sep else {
            return .problem("Give it a name and its steps, master, like: learn this: Friday tidy up = say time to tidy; set a timer for 10 minutes.")
        }
        let quotes = CharacterSet(charactersIn: " \"'“”")
        let name = sep[1].trimmingCharacters(in: quotes).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .problem("Give the routine a name, master.") }
        let pieces = parts(sep[2])
        guard !pieces.isEmpty else { return .problem("Tell me what to do after the equals sign, master.") }
        var steps: [RoutineStep] = []
        for piece in pieces {
            guard let one = step(piece) else {
                let shown = piece.count > 60 ? String(piece.prefix(60)) + "…" : piece
                return .problem("I don't know that step yet, master: “\(shown)”. I can do say, flashlight, timer, alarm, reminder, brightness, open, play, directions, text, call, email, shortcut, weather, agenda, reminders, battery and forget.")
            }
            steps.append(one)
        }
        return .lesson(name: name, steps: steps)
    }

    /// Steps are split on ";", then "then" and commas inside each piece, but only when
    /// every part is a step the parser knows. So "text Sam saying hi, I am late" stays one step.
    static func parts(_ text: String) -> [String] {
        let bySemi = split(text, on: #"\s*;\s*"#)
        if bySemi.count > 1 { return bySemi.flatMap { subparts($0) } }
        return subparts(text)
    }

    /// " then " and commas split a piece only when every part is a known step.
    /// So "flashlight on, brightness 40" is two steps, while "say Ready, then go" and
    /// "text Sam saying I will call then leave" stay whole with their words untouched.
    static func subparts(_ text: String) -> [String] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return [] }
        for pattern in [#"\s+\bthen\b\s+"#, #"\s*,\s*"#] {
            let pieces = split(t, on: pattern)
            if pieces.count > 1, pieces.allSatisfy({ step($0) != nil }) { return pieces }
        }
        return [t]
    }

    /// Splits on a regular expression, keeping the order and dropping empty parts.
    static func split(_ text: String, on pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [text] }
        let ns = text as NSString
        var out: [String] = []
        var start = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: start, length: m.range.location - start)))
            start = m.range.location + m.range.length
        }
        out.append(ns.substring(from: start))
        return out.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// One step of the handful Alfred can do; nil for anything else, so nothing unknown is ever saved.
    static func step(_ raw: String) -> RoutineStep? {
        // `s` keeps the owner's punctuation for words he will say or send; `bare` drops a final . ! ? for commands.
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = s.trimmingCharacters(in: CharacterSet(charactersIn: ".!?")).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let c = g(#"^say\s*[:,]?\s+(.+)$"#, s) { return RoutineStep(tool: "say", args: ["text": c[1]]) }
        if let c = g(#"^(?:turn\s+)?(on|off)\s+(?:the\s+)?flashlight$"#, bare) ?? g(#"^(?:turn\s+)?(?:the\s+)?flashlight\s+(on|off)$"#, bare) {
            return RoutineStep(tool: "flashlight", args: ["on": c[1].lowercased() == "on" ? "true" : "false"])
        }
        if let c = g(#"^(?:set\s+)?(?:a\s+)?timer\s+(?:for\s+)?(\d+)\s*(?:minutes?|mins?)(?:\s*,?\s*(?:called|named|labelled|labeled)\s+(.+))?$"#, bare) {
            var a = ["minutes": c[1]]
            if !c[2].isEmpty { a["label"] = c[2] }
            return RoutineStep(tool: "set_timer", args: a)
        }
        if let c = g(#"^(?:set\s+)?(?:an?\s+)?alarm\s+(?:for|at)\s+(.+)$"#, bare) {
            var when = c[1].trimmingCharacters(in: .whitespaces)
            let ask = g(#"\bask me\b"#, when) != nil
            when = when.replacingOccurrences(of: #"\s*(?:,|and)?\s*ask me(?:\s+first)?$"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespaces)
            guard let time = clock(when) else { return nil }
            return RoutineStep(tool: "set_alarm", args: ["time": time, "ask": ask ? "yes" : "no"])
        }
        if let c = g(#"^remind me to\s+(.+)$"#, bare) {
            var title = c[1].trimmingCharacters(in: .whitespaces)
            var due: String?
            if let t = g(#"^(.+?)\s+(?:at|by)\s+(\d{1,2}(?::\d{2})?\s*(?:[ap]\.?m\.?)?)$"#, title) {
                guard let time = clock(t[2]) else { return nil }
                title = t[1].trimmingCharacters(in: .whitespaces)
                due = time
            }
            guard !title.isEmpty else { return nil }
            var a = ["title": title]
            if let due { a["due"] = due }
            return RoutineStep(tool: "create_reminder", args: a)
        }
        if let c = g(#"^(?:set\s+)?(?:the\s+)?brightness\s+(?:to\s+)?(\d{1,3})\s*%?$"#, bare) {
            return RoutineStep(tool: "set_brightness", args: ["level": c[1]])
        }
        if let c = g(#"^(?:open|launch)\s+(?:the\s+)?(.+)$"#, bare) {
            var name = c[1].trimmingCharacters(in: .whitespaces)
            if name.lowercased().hasSuffix(" app") { name = String(name.dropLast(4)) }
            if name.lowercased().hasPrefix("the ") { name = String(name.dropFirst(4)) }
            return name.isEmpty ? nil : RoutineStep(tool: "open_app", args: ["name": name])
        }
        if let c = g(#"^play\s+(.+?)\s+on\s+(spotify|apple(?:\s+music)?)$"#, bare) {
            return RoutineStep(tool: "play_music", args: ["query": c[1], "app": c[2].lowercased().hasPrefix("spotify") ? "spotify" : "apple"])
        }
        if let c = g(#"^play\s+(.+)$"#, bare) { return RoutineStep(tool: "play_music", args: ["query": c[1], "app": "apple"]) }
        if let c = g(#"^(?:directions|route)\s+to\s+(.+)$"#, bare) {
            var place = c[1].trimmingCharacters(in: .whitespaces)
            var mode = "driving"
            let modes: [(String, String)] = [(#"^(.+?)\s+(?:by car|driving)$"#, "driving"), (#"^(.+?)\s+(?:on foot|walking)$"#, "walking"), (#"^(.+?)\s+(?:by transit|by bus|by train|transit)$"#, "transit")]
            for (pattern, value) in modes {
                guard let m = g(pattern, place) else { continue }
                place = m[1].trimmingCharacters(in: .whitespaces)
                mode = value
                break
            }
            return place.isEmpty ? nil : RoutineStep(tool: "directions", args: ["destination": place, "mode": mode])
        }
        if let c = g(#"^(?:text|message|send a message to)\s+(.+?)\s+(?:saying|that says|with)\s+(.+)$"#, s) {
            return RoutineStep(tool: "send_message", args: ["to": c[1], "body": c[2]])
        }
        if let c = g(#"^call\s+(.+)$"#, bare) { return RoutineStep(tool: "call", args: ["number": c[1]]) }
        if let c = g(#"^(?:email|send an email to|send email to)\s+(\S+@\S+)\s+about\s+(.+?)\s+(?:saying|with)\s+(.+)$"#, s) {
            return RoutineStep(tool: "send_email", args: ["to": c[1], "subject": c[2], "body": c[3]])
        }
        if let c = g(#"^(?:email|send an email to|send email to)\s+(\S+@\S+)\s+(?:saying|with)\s+(.+)$"#, s) {
            return RoutineStep(tool: "send_email", args: ["to": c[1], "body": c[2]])
        }
        if let c = g(#"^(?:run|start)\s+(?:the\s+)?shortcut\s+(.+)$"#, bare) { return RoutineStep(tool: "run_shortcut", args: ["name": c[1]]) }
        if g(#"^(?:(?:get|check)\s+)?(?:the\s+)?weather$"#, bare) != nil { return RoutineStep(tool: "get_weather") }
        if let c = g(#"^(?:(?:get|check)\s+)?(?:the\s+)?weather\s+(?:in|for)\s+(.+)$"#, bare) { return RoutineStep(tool: "get_weather", args: ["place": c[1]]) }
        if let c = g(#"^(?:(?:read|check|show)\s+)?(?:my\s+)?(?:agenda|calendar)(?:\s+(?:for\s+)?(today|tomorrow))?$"#, bare) {
            return RoutineStep(tool: "list_events", args: ["day": c[1].isEmpty ? "today" : c[1].lowercased()])
        }
        if let c = g(#"^(?:(?:read|check|show)\s+)?(?:my\s+)?reminders?(?:\s+(today|all))?$"#, bare) {
            return RoutineStep(tool: "list_reminders", args: ["scope": c[1].isEmpty ? "today" : c[1].lowercased()])
        }
        if g(#"^(?:(?:check|read)\s+)?(?:the\s+)?(?:battery|battery status|device status)$"#, bare) != nil { return RoutineStep(tool: "device_status") }
        if let c = g(#"^forget\s+(?:the\s+memory\s+about\s+|that\s+)?(.+)$"#, bare) { return RoutineStep(tool: "forget", args: ["about": c[1]]) }
        return nil
    }

    /// "7", "7:30", "7 am", "7.30 pm" and "19:00" all become "HH:MM"; nil for a time that does not exist.
    static func clock(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = g(#"^(\d{1,2})(?:[:.](\d{2}))?\s*([ap])\.?m\.?$"#, s) {
            let h0 = Int(c[1]) ?? -1
            let m = c[2].isEmpty ? 0 : (Int(c[2]) ?? -1)
            guard (1...12).contains(h0), (0...59).contains(m) else { return nil }
            var h = h0 % 12
            if c[3].lowercased() == "p" { h += 12 }
            return String(format: "%02d:%02d", h, m)
        }
        if let c = g(#"^(\d{1,2}):(\d{2})$"#, s) {
            guard let h = Int(c[1]), let m = Int(c[2]), (0...23).contains(h), (0...59).contains(m) else { return nil }
            return String(format: "%02d:%02d", h, m)
        }
        if let c = g(#"^(\d{1,2})$"#, s) {
            guard let h = Int(c[1]), (0...23).contains(h) else { return nil }
            return String(format: "%02d:00", h)
        }
        return nil
    }

    /// The whole match (index 0) and its groups; nil when the pattern is not found.
    static func g(_ pattern: String, _ text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }
}

/// The voice side of "learn this": teaches, lists and forgets routines. Everything it saves is an
/// ordinary Routine, so every acting step still goes through Tools.run and ConsentPolicy as usual.
@MainActor final class LearnStore: ObservableObject {
    static let shared = LearnStore()
    /// The last line for the typed "Teach Alfred" screen.
    @Published var line = ""
    private static let listPhrases: Set<String> = ["what have you learned", "what routines do i have", "list my routines", "list routines"]

    /// What the typed screen sends: a sentence that already reads as a lesson goes unchanged,
    /// even when it starts with "Alfred, learn this".
    static func command(_ typed: String) -> String {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return LearnParser.parse(text) != nil ? text : "learn this: " + text
    }

    /// nil when the words are not about learning, listing or forgetting a routine.
    func heard(_ text: String) async -> AgentOutcome? {
        guard !OfflineBrain.shared.awaitsAnswer else { return nil }
        if let parsed = LearnParser.parse(text) {
            if DeviceLock.isLocked { return AgentOutcome(text: "Unlock your iPhone first, master, and then teach me.", actions: []) }
            switch parsed {
            case .problem(let why):
                return AgentOutcome(text: why, actions: [])
            case .lesson(let name, let steps):
                if let why = Routines.shared.save(Routine(name: name, steps: steps, on: true)) { return AgentOutcome(text: why, actions: []) }
                return AgentOutcome(text: "Learned, master. Say “\(name)” when you want it. Every step still asks as it would by itself.", actions: [])
            }
        }
        let said = Assistant.nameless(text)
        if Self.listPhrases.contains(said) {
            if DeviceLock.isLocked { return AgentOutcome(text: "Unlock your iPhone first, master, and I'll list them.", actions: []) }
            let names = Routines.shared.list.map(\.name)
            return AgentOutcome(text: names.isEmpty ? "I have no routines saved, master." : "Your routines, master: " + names.joined(separator: ", ") + ".", actions: [])
        }
        if let c = LearnParser.g(#"^unlearn\s+(?:the\s+)?(?:routine\s+)?(.+)$"#, said) {
            if DeviceLock.isLocked { return AgentOutcome(text: "Unlock your iPhone first, master, and then I can forget a routine.", actions: []) }
            let want = Assistant.nameless(c[1])
            guard let r = Routines.shared.list.first(where: { Assistant.nameless($0.name) == want }) else {
                return AgentOutcome(text: "I have no routine called “\(c[1])”, master.", actions: [])
            }
            await Routines.shared.delete(r)
            let gone = !Routines.shared.list.contains { $0.id == r.id }
            return AgentOutcome(text: gone ? "Forgotten “\(r.name)”, master." : "I kept “\(r.name)”, master.", actions: [])
        }
        return nil
    }
}

// MARK: - Settings screen

/// Opened from Routines in Settings. The same sentences can be spoken or typed here.
struct LearnView: View {
    @ObservedObject private var routines = Routines.shared
    @ObservedObject private var learn = LearnStore.shared
    @State private var typed = ""

    var body: some View {
        Form {
            Section {
                Text("Say “Alfred, learn this: …” then a name, an equals sign, and the steps. For example: “Alfred, learn this: Friday tidy up = say time to tidy; turn on the flashlight; set a timer for 10 minutes”. Say the name later and Alfred does the steps. Every step still asks you as it would by itself.")
                TextField("learn this: Friday tidy up = …", text: $typed, axis: .vertical)
                    .accessibilityLabel("Lesson to teach")
                Button("Teach Alfred") {
                    let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    Task {
                        let said = LearnStore.command(text)
                        let reply = (await learn.heard(said))?.text ?? ""
                        learn.line = reply
                        if reply.hasPrefix("Learned") { typed = "" }
                    }
                }
                .frame(minHeight: 44)
                if !learn.line.isEmpty { Text(learn.line).font(.footnote) }
            } header: {
                Text("Teach a phrase")
            } footer: {
                Text("Up to eight steps. A lesson is only saved when Alfred can do every step.")
            }
            Section("What Alfred can do") {
                ForEach(StepKind.all, id: \.tool) { kind in Text(kind.title) }
            }
            Section("Your routines") {
                ForEach(routines.list) { r in
                    VStack(alignment: .leading) {
                        Text(r.name)
                        Text("\(r.steps.count) step\(r.steps.count == 1 ? "" : "s") · " + (r.on ? "heard by name" : "off")).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .eveningPage()
        .navigationTitle("Teach Alfred")
    }
}
