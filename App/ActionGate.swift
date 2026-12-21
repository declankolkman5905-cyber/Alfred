import Foundation

/// Where the turn that queued a phone action got its information from.
enum ActionOrigin: Equatable, Sendable {
    /// No outside content reached the model during the turn: only the owner's own words.
    case ownerOnly
    /// At least one untrusted tool result (a web page, a calendar invite, a contact note, the
    /// clipboard) reached the model during the turn, so the action may be one an attacker asked for.
    case outsideContent
}

/// The pure rules for holding a phone action until the owner confirms: whether an action needs
/// confirmation and what the prompt says. No UI or authentication here, so these are tested on
/// their own; the app layer asks the owner.
enum ActionGate {
    /// The longest part of the action's label shown in the prompt.
    static let labelLimit = 120

    /// What Alfred says when the owner declines, or authentication is unavailable or fails.
    static let declined = "Very good. I've left that for you to do yourself."

    /// Whether an already user-approved action needs device-owner authentication as a second check.
    /// Every queued action still requires a native on-screen approval. Outside or unmarked origins
    /// additionally require Face ID or the device passcode; this fails closed after a restart.
    static func needsOwner(_ origin: ActionOrigin?) -> Bool {
        switch origin {
        case .ownerOnly?: return false
        case .outsideContent?, nil: return true
        }
    }

    /// The origin of every action from a turn; an image (a screen frame or a photo) counts as
    /// outside content because it can show text someone else wrote.
    static func origin(sawOutsideContent: Bool, sawImage: Bool = false) -> ActionOrigin {
        sawOutsideContent || sawImage ? .outsideContent : .ownerOnly
    }

    /// How the prompt names a link the model asked to open: the site for a web link, otherwise
    /// the app its scheme opens.
    static func linkLabel(_ link: String) -> String {
        guard let u = URL(string: link), let scheme = u.scheme else {
            return "the link opens"
        }
        let lowerScheme = scheme.lowercased()
        if lowerScheme == "http" || lowerScheme == "https" {
            if let host = u.host, !host.isEmpty {
                return "the link to \(host) opens"
            }
            return "the link opens"
        }
        return "the \(lowerScheme) link opens"
    }

    /// The prompt: says outside content came first, then names the action on one line. The label
    /// is cut at its first "; " (dropping notes such as "the user taps Send") and capped at
    /// `labelLimit` characters.
    static func reason(assistant: String, label: String) -> String {
        let head = label.range(of: "; ").map { String(label[..<$0.lowerBound]) } ?? label
        let oneLine = head.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        let named = oneLine.isEmpty ? "a phone action" : oneLine
        let capital = named.prefix(1).uppercased() + named.dropFirst()
        let short = capital.count > labelLimit ? String(capital.prefix(labelLimit - 1)) + "…" : capital
        let end = short.hasSuffix(".") || short.hasSuffix("…") ? "" : "."
        return "\(assistant) used saved or external context. Confirm: \(short)\(end)"
    }
}

/// What has to happen before a tool call goes ahead.
enum ConsentDecision: Equatable { case run, ask, askWithOwnerCheck }

/// What the current request has been exposed to. Everything false means only the owner's own words.
struct OriginFacts: Equatable {
    /// Web pages, search results, the clipboard, agent files: anything a stranger may have written.
    var outsideContent = false
    var image = false
    var agent = false
    var background = false
    var pilot = false
    /// Calendar, reminder or saved-memory text: it can carry others' words into what gets sent.
    var personalText = false
    var contacts = false
    /// Calendar, contacts, memories, clipboard, location, screen or photo reached the model.
    var privateData = false
    var screenMentioned = false
    var clipboardMentioned = false

    var ownerDirect: Bool { !(outsideContent || image || agent || background || pilot) }
}

/// The approval policy. Pure: no UI, so it is tested on its own.
enum ConsentPolicy {
    private static let reads: Set<String> = ["list_events", "list_reminders", "find_contact", "get_location", "get_weather",
                                             "search_memory", "device_status", "read_clipboard", "look_at_screen", "agent_file"]
    private static let reversible: Set<String> = ["set_timer", "set_alarm", "create_reminder", "create_event", "set_brightness",
                                                  "flashlight", "copy_to_clipboard", "save_note", "remember", "directions",
                                                  "play_music", "open_app", "deep_research"]
    private static let contactTools: Set<String> = ["send_message", "send_email", "call"]
    private static let webTools: Set<String> = ["web_search", "get_news", "read_webpage"]

    /// `mode` is Settings.approvalMode: anything but "smart" asks every time. Unknown tools fail closed.
    static func decide(_ tool: String, _ f: OriginFacts, mode: String) -> ConsentDecision {
        if webTools.contains(tool) { return f.privateData ? .ask : .run }
        let smart = mode == "smart"
        if reads.contains(tool) {
            let mentioned = (tool != "look_at_screen" || f.screenMentioned) && (tool != "read_clipboard" || f.clipboardMentioned)
            return smart && f.ownerDirect && mentioned ? .run : .ask
        }
        var tainted = !f.ownerDirect
        // Messages, calls, links and shortcuts can carry data out, so private text taints them too.
        if contactTools.contains(tool) { tainted = tainted || f.personalText }
        if tool == "open_url" || tool == "run_shortcut" { tainted = tainted || f.personalText || f.contacts }
        if tainted { return .askWithOwnerCheck }
        if tool == "deep_research" && f.privateData { return .ask }
        if reversible.contains(tool) || contactTools.contains(tool) { return smart ? .run : .ask }
        if ["forget", "run_shortcut", "open_url", "run_agent", "start_pilot", "list_agents"].contains(tool) { return .ask }
        return .askWithOwnerCheck
    }

    /// Marks a queued phone action. `preapproved` (open with no sheet) is only ever set for a `.run`.
    static func stamp(_ action: PendingAction, _ facts: OriginFacts, mode: String) -> PendingAction {
        var a = action
        let decision = decide(a.tool, facts, mode: mode)
        a.preapproved = decision == .run
        a.origin = decision == .askWithOwnerCheck ? .outsideContent : .ownerOnly
        return a
    }
}

/// Checks on model-written destinations and the owner's words.
extension ActionGate {
    private static let contactWords = "(?:text|message|msg|sms|imessage|whatsapp|email|e-mail|call|phone|ring|facetime|tell|send|reply|respond)"

    /// Only this request's words count, and "don't call" is a refusal.
    static func askedToContact(_ words: String) -> Bool {
        let denial = "\\b(?:don['’]?t|do not|never|no need to)\\s+(?:(?:you|ever|please|actually|even|go|and|try|to)\\s+){0,3}\(contactWords)\\b"
        let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        return words.range(of: "\\b\(contactWords)\\b", options: options) != nil && words.range(of: denial, options: options) == nil
    }

    static func isEmail(_ s: String) -> Bool {
        s.range(of: "^[^\\s@,;:/?&#]+@[^\\s@,;:/?&#]+$", options: .regularExpression) != nil
    }

    /// The digits (with a leading +) of one phone number, or nil when the text is anything else.
    static func dialString(_ s: String) -> String? {
        guard s.range(of: "^\\+?[0-9 ().-]{3,}$", options: .regularExpression) != nil else { return nil }
        let digits = s.filter { ("0"..."9").contains($0) }
        guard (3...15).contains(digits.count) else { return nil }
        return (s.hasPrefix("+") ? "+" : "") + digits
    }
}

/// Which words point at what is on the screen, and which tools an agent file allows.
extension ActionGate {
    /// Lower case, straight apostrophes, and without talk about the screen itself (brightness, locking).
    private static func screenWords(_ words: String) -> String {
        var t = words.lowercased().replacingOccurrences(of: "’", with: "'")
        let device = ["screen[ -]?(?:brightness|time|record(?:ing)?|rotation|lock|saver|protector)",
                      "brightness (?:of|on|for) (?:my |the |this )?screen",
                      "(?:dim|brighten|darken|unlock|wake|rotate|record|keep|turn(?: up| down| on| off)?) (?:my |the |this )?screen",
                      "lock (?:my |the )screen",
                      "screen (?:(?:is|to|a|bit|little|too|much|less|more) )*(?:bright(?:er)?|dim(?:mer)?|dark(?:er)?|off|awake)",
                      "take (?:a |another )?screen ?shot"]
        for p in device { t = t.replacingOccurrences(of: "\\b\(p)\\b", with: " ", options: .regularExpression) }
        return t
    }

    /// The screen or a screenshot by name, so an older screenshot may be meant.
    static func namesScreen(_ words: String) -> Bool {
        screenWords(words).range(of: "\\b(?:on)?screen(?:[ -]?(?:shot|grab))?s?\\b", options: .regularExpression) != nil
    }

    /// Whether the request is about something the owner can see, so the screen goes along.
    static func mentionsScreen(_ words: String) -> Bool {
        if namesScreen(words) { return true }
        let it = "(?:this|that|these|those)"
        // A bare "this" must end the thought: "translate this", "read that to me", not "check this Friday".
        let end = "(?= *(?:$|[?.!,]| (?:to|for|into|in|out|aloud|please|saying|with|and)\\b))"
        let things = "(?:page|article|website|email|message|text|post|tweet|thread|comment|photo|picture|image|video|chart|graph|diagram|button|error|pop-?up|link|form|menu|paragraph|sentence|word|meme|document|letter|receipt|bill|notification|icon|symbol|sign)s?"
        let patterns = [
            "\(it) (?:(?:news|web|error|last|whole|long|little|big|red|blue|green) )?\(things)\\b(?! office)",
            "the (?:chart|graph|diagram|button|error|pop-?up|paragraph|meme)s?\\b",
            "(?:look at|check|translate|explain|summari[sz]e|read|reply to|respond to|answer|solve|proofread|think (?:of|about)|help me (?:with|understand)) \(it)(?: one)?\(end)",
            "read it (?:out|aloud|to me)\\b",
            "what(?:'?s| is| are) \(it)(?= *(?:$|[?.!,]| (?:thing|one|about|here|please)\\b))",
            "what does (?:\(it) (?:say|mean)|it say)\\b",
            "is this (?:a |an )?(?:scam|spam|phishing|legit|real|fake|safe)\\b", "is that (?:a )?(?:scam|spam|phishing)\\b",
            "who(?:'?s| is| are) \(it)\\b", "who(?:'s| is) (?:he|she)[?.!]*$",
            "which (?:one (?:should|is|do|would|looks)|of (?:these|those))\\b",
            "what (?:am i|are we) looking at\\b", "what i(?:'m| am) looking at\\b"
        ]
        let said = screenWords(words)
        return patterns.contains { said.range(of: "\\b" + $0, options: .regularExpression) != nil }
    }

    /// The `tools:` entry of an agent file's header. nil (no entry, or "all") is every tool; an entry that
    /// names nothing is none. Reads "a, b", "[a, b]" and "- a" lines below the key.
    static func agentTools(_ header: String) -> Set<String>? {
        var found: [String]? = nil, listing = false
        for line in header.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.isEmpty || line.hasPrefix("#") { continue }
            if listing && line.hasPrefix("-") { found?.append(String(line.dropFirst())); continue }
            listing = false
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[0].lowercased() == "tools" else { continue }
            found = parts[1].split(separator: ",").map(String.init)
            listing = parts[1].isEmpty
        }
        guard let found else { return nil }
        let names = Set(found.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t[]\"'")).lowercased() }.filter { !$0.isEmpty })
        return names.contains("all") ? nil : names
    }
}
