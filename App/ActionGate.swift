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
    /// The answer just before this request was built on other people's words.
    var followsOutside = false
    /// Any earlier turn sent along was.
    var outsideInHistory = false
    /// Saved memories or earlier chats are in the prompt.
    var memoryAttached = false
    /// What a web tool would send is the owner's own words, empty, or a link this turn's searches listed.
    var knownText = false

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
        if webTools.contains(tool) {
            if f.knownText { return .run }
            if f.privateData { return .ask }
            // Only a page's address can go to a stranger's server, carrying the memories along.
            let outside = f.outsideContent || f.image || f.personalText || f.outsideInHistory
            return tool == "read_webpage" && f.memoryAttached && outside ? .ask : .run
        }
        let smart = mode == "smart"
        if reads.contains(tool) {
            let mentioned = (tool != "look_at_screen" || f.screenMentioned) && (tool != "read_clipboard" || f.clipboardMentioned)
            return smart && f.ownerDirect && mentioned ? .run : .ask
        }
        var tainted = !f.ownerDirect
        // Messages, calls, links and shortcuts can carry data out, so private text taints them too.
        if contactTools.contains(tool) { tainted = tainted || f.personalText }
        if tool == "open_url" || tool == "run_shortcut" { tainted = tainted || f.personalText || f.contacts || f.followsOutside }
        if tainted { return .askWithOwnerCheck }
        if tool == "deep_research" && f.privateData { return .ask }
        if contactTools.contains(tool) && f.followsOutside { return .ask }
        if reversible.contains(tool) || contactTools.contains(tool) { return smart ? .run : .ask }
        if ["forget", "run_shortcut", "open_url", "run_agent", "start_pilot", "list_agents"].contains(tool) { return .ask }
        return .askWithOwnerCheck
    }

    /// Whether an answer may repeat other people's words. One given without any tool can only re-tell the
    /// conversation, so it keeps the mark of the answer before it.
    static func carriesOthersWords(_ f: OriginFacts, usedTools: Bool) -> Bool {
        f.outsideContent || f.image || f.personalText || (f.followsOutside && !usedTools)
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
        s.range(of: "^[^\\s@,;:/?&#%]+@[^\\s@,;:/?&#%]+$", options: .regularExpression) != nil
    }

    /// Whether what goes to the web is empty or stands in the owner's words as whole words. Case, repeated
    /// spaces and outer punctuation don't count; nor do a link's http(s)://, leading www. and trailing slash.
    /// Anything else in a link reaches its server, so there punctuation and the case after the host do count.
    static func knownText(_ sent: String, in words: String) -> Bool {
        func spaced(_ s: String) -> String { s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
        let outer = CharacterSet.punctuationCharacters.union(.symbols).union(.whitespaces)
        let text = spaced(sent)
        if text.isEmpty { return true }
        let before = "(?<!\\S)[\\p{P}\\p{S}]*", after = "[\\p{P}\\p{S}]*(?!\\S)"
        if text.lowercased().hasPrefix("http") {
            var link = text.replacingOccurrences(of: "^https?://(?:www\\.)?", with: "", options: [.regularExpression, .caseInsensitive])
            if link.hasSuffix("/") { link.removeLast() }
            guard !link.isEmpty, !link.contains(" ") else { return false }
            let host = link.prefix { !"/?#".contains($0) }
            let exact = "(?i:(?:https?://)?(?:www\\.)?\(NSRegularExpression.escapedPattern(for: String(host))))"
                + NSRegularExpression.escapedPattern(for: String(link.dropFirst(host.count)))
            return spaced(words).range(of: before + exact + after, options: .regularExpression) != nil
        }
        let core = text.trimmingCharacters(in: outer)
            .replacingOccurrences(of: "^(?:https?://)?(?:www\\.)?", with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: outer)
        guard !core.isEmpty else { return false }
        let pattern = before + "(?:https?://)?(?:www\\.)?" + NSRegularExpression.escapedPattern(for: core) + after
        return spaced(words).range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The results' own links in Web.search's text: the third line of each "1. title / snippet / link", or
    /// the address that ends the Wikipedia fallback. Links inside titles and snippets are left out.
    static func resultLinks(_ results: String) -> Set<String> {
        let lines = results.components(separatedBy: "\n")
        var links = Set(lines.indices.dropFirst(2).filter {
            lines[$0].hasPrefix("http") && lines[$0 - 2].range(of: "^[0-9]+\\. ", options: .regularExpression) != nil
        }.map { lines[$0] })
        if let r = results.range(of: "(?<=\\()https://en\\.wikipedia\\.org/wiki/[^\\s()]+(?=\\)$)", options: .regularExpression) {
            links.insert(String(results[r]))
        }
        return links
    }

    /// The digits (with a leading +) of one phone number, or nil when the text is anything else.
    static func dialString(_ s: String) -> String? {
        guard s.range(of: "^\\+?[0-9 ().-]{3,}$", options: .regularExpression) != nil else { return nil }
        let digits = s.filter { ("0"..."9").contains($0) }
        guard (3...15).contains(digits.count) else { return nil }
        return (s.hasPrefix("+") ? "+" : "") + digits
    }
}
