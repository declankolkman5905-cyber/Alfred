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

    private static let runWords = "(?:run|start|launch|use|execute|trigger|open)"

    /// A shortcut that is not a listed helper: the owner said its name and asked for it in this request.
    static func askedToRun(_ name: String, in words: String) -> Bool {
        let named = "(?<![\\p{L}\\p{N}_])\(NSRegularExpression.escapedPattern(for: name))(?![\\p{L}\\p{N}_])"
        let denial = "\\b(?:don['’]?t|do not|never|no need to)\\s+(?:(?:you|ever|please|actually|even|go|and|try|to)\\s+){0,3}\(runWords)\\b"
        let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        return name.count > 2 && words.range(of: named, options: options) != nil
            && words.range(of: "\\b\(runWords)\\b", options: options) != nil && words.range(of: denial, options: options) == nil
    }

    /// The travel mode Maps opens for a `dirflg` code.
    static func travelMode(_ code: String?) -> String {
        code == "w" ? "Walking" : code == "r" ? "Transit" : "Driving"
    }

    /// A model's on/off value: a boolean, 0 or 1, or a word for either. nil for anything else.
    static func switchState(_ value: Any?) -> Bool? {
        if let n = value as? NSNumber { return n.doubleValue == 1 ? true : n.doubleValue == 0 ? false : nil }
        guard let s = value as? String else { return nil }
        return ["true": true, "on": true, "1": true, "false": false, "off": false, "0": false][s.trimmingCharacters(in: .whitespaces).lowercased()]
    }

    /// A model's brightness as 0 to 1; above 1, or with a % sign, it is a percentage. nil for anything else.
    static func brightness(_ value: Any?) -> Double? {
        // A JSON true is also a number (1) to Foundation, but it is not a level.
        if let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
        var text = (value as? String)?.trimmingCharacters(in: .whitespaces)
        let percent = text?.hasSuffix("%") == true
        if percent { text?.removeLast() }
        guard let x = text.flatMap({ Double($0) }) ?? (value as? NSNumber)?.doubleValue, x >= 0, x <= 100 else { return nil }
        return percent || x > 1 ? x / 100 : x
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
