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
    /// Calendar, contacts, memories, clipboard, location, screen or photo reached the model, or what this call
    /// sends to the web repeats a detail of an earlier private answer.
    var privateData = false
    var screenMentioned = false
    var clipboardMentioned = false
    /// The answer just before this request was built on other people's words.
    var followsOutside = false
    /// Any earlier turn sent along was.
    var outsideInHistory = false
    /// Saved memories or earlier chats are in the prompt.
    var memoryAttached = false
    /// An earlier turn sent along held private data: a contact, the calendar, a picture.
    var privateInHistory = false
    /// The iPhone was locked when the request came, so it may not be the owner's.
    var locked = false
    /// What a web tool would send is the owner's own words, empty, or a link this turn's searches listed.
    var knownText = false
    /// Screen sharing is off, so the owner's own tap on Start Broadcast still has to come.
    var sharingOff = false

    var ownerDirect: Bool { !(outsideContent || image || agent || background || pilot) }
}

/// The approval policy. Pure: no UI, so it is tested on its own.
enum ConsentPolicy {
    private static let reads: Set<String> = ["list_events", "list_reminders", "list_timers", "find_contact", "get_location", "get_weather",
                                             "search_memory", "device_status", "read_clipboard", "look_at_screen", "agent_file"]
    private static let reversible: Set<String> = ["set_timer", "set_alarm", "create_reminder", "create_event", "set_brightness", "complete_reminder",
                                                  "flashlight", "copy_to_clipboard", "save_note", "remember", "directions",
                                                  "play_music", "open_app", "deep_research", "share_screen", "stop_sharing"]
    private static let contactTools: Set<String> = ["send_message", "send_email", "call"]
    private static let webTools: Set<String> = ["web_search", "get_news", "read_webpage"]
    /// The only actions that still run on a locked iPhone: they show and change nothing the owner has saved.
    private static let whileLocked: Set<String> = ["set_timer", "set_alarm", "create_reminder", "flashlight"]

    /// `mode` is Settings.approvalMode: anything but "smart" asks every time. Unknown tools fail closed.
    static func decide(_ tool: String, _ f: OriginFacts, mode: String) -> ConsentDecision {
        if webTools.contains(tool) {
            if f.knownText { return .run }
            if f.privateData { return .ask }
            // Only a page's address can go to a stranger's server, carrying the memories along.
            let outside = f.outsideContent || f.image || f.personalText || f.outsideInHistory
            return tool == "read_webpage" && f.memoryAttached && outside ? .ask : .run
        }
        // Ending the share gives nothing away, and from another app no sheet could be shown.
        if tool == "stop_sharing" && !f.agent && !f.background { return .run }
        let smart = mode == "smart"
        if reads.contains(tool) {
            // Siri and the wake word also answer on a locked iPhone. No sheet can be shown there, so this waits for the owner.
            if f.locked && !["get_weather", "device_status"].contains(tool) { return .ask }
            let mentioned = (tool != "look_at_screen" || f.screenMentioned) && (tool != "read_clipboard" || f.clipboardMentioned)
            return smart && f.ownerDirect && mentioned ? .run : .ask
        }
        // Saving can replace an older memory.
        if tool == "remember" && f.locked { return .ask }
        var tainted = !f.ownerDirect
        // Messages, calls, links and shortcuts can carry data out, so private text taints them too.
        if contactTools.contains(tool) { tainted = tainted || f.personalText }
        if tool == "open_url" || tool == "run_shortcut" { tainted = tainted || f.personalText || f.contacts || f.followsOutside }
        if tainted { return .askWithOwnerCheck }
        if tool == "deep_research" && f.privateData { return .ask }
        if contactTools.contains(tool) && f.followsOutside { return .ask }
        if reversible.contains(tool) || contactTools.contains(tool) {
            return smart && (!f.locked || whileLocked.contains(tool)) ? .run : .ask
        }
        // Nothing is seen before the owner taps Start Broadcast; that tap is the approval. The goal must be the owner's own idea.
        if tool == "start_pilot" && smart && !f.locked && f.sharingOff && !f.followsOutside && !f.outsideInHistory && !f.personalText && !f.contacts && !f.privateInHistory && !f.privateData { return .run }
        if ["forget", "run_shortcut", "open_url", "run_agent", "start_pilot", "list_agents",
            "change_reminder", "delete_reminder", "change_event", "delete_event", "cancel_timer"].contains(tool) { return .ask }
        return .askWithOwnerCheck
    }

    /// Whether an answer may repeat other people's words. One given without any tool can only re-tell the
    /// conversation, so it keeps the mark of the answer before it.
    /// On a locked iPhone the question itself may be a stranger's.
    static func carriesOthersWords(_ f: OriginFacts, usedTools: Bool) -> Bool {
        f.locked || f.outsideContent || f.image || f.personalText || (f.followsOutside && !usedTools)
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
    private static let contactWords = "(?:text|message|msg|sms|imessage|whatsapp|email|e-mail|call|phone|ring|facetime|tell|send|reply|respond"
        + "|let\\s+(?!me\\b|us\\b|it\\b)\\S+(?:\\s+\\S+){0,2}\\s+know|drop\\s+\\S+(?:\\s+\\S+)?\\s+a\\s+(?:line|note))"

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

/// Whether a text for the web gives away something from an earlier private answer.
extension ActionGate {
    /// These give nothing away by themselves, so an ordinary web question doesn't ask. First names that are also
    /// words (Grace, Rose) are left out on purpose, and so is all that has to do with health.
    private static let everyday = Set(plainWords("""
        today tonight tomorrow yesterday morning afternoon evening night noon midnight day week weekend month year hour minute second date time daily
        weekly monthly yearly early earlier late later latest soon next last past previous current currently recent recently now ago since until
        monday tuesday wednesday thursday friday saturday sunday january february march april may june july august september october november december
        spring summer autumn winter season holiday christmas easter birthday anniversary clock
        zero one two three four five six seven eight nine ten eleven twelve twenty thirty forty fifty hundred thousand million billion dozen half quarter
        first third fourth fifth once twice percent degree celsius fahrenheit mile metre meter kilometre kilometer
        weather forecast temperature rain rainy snow snowy wind windy cloud cloudy sunny sunshine storm thunderstorm fog mist warm cold cool humid clear
        shower drizzle overcast breeze light mild chilly partly expect chance dry wet high low
        calendar event appointment meeting reminder schedule plan planned agenda item title note alarm timer due diary breakfast lunch dinner coffee tea
        party call visit trip travel start begin finish end free busy available nothing anything something everything
        people person family friend home house work office school room place street road city town country area address phone number email message text
        contact name location team game match league player sport football soccer basketball tennis film movie cinema theatre concert music song book
        show series food restaurant cafe recipe hotel flight train station airport ticket museum park car bus gym class course project report
        news headline update best better good great nice fine popular review rating price cost cheap cheapest buy pay sale deal store shop compare
        comparison versus result score live stream watch video photo picture image map direction route open opening close closed official site website
        page link online internet web search find look tell make need want help guide tip idea example information detail fact meaning mean definition
        define explain history story summary overview list type kind difference world global international national state public near nearby around
        where there here have has had having been being were does doing done going goes come coming came take taking give given keep said says told like
        think know known thing someone everyone them they your yours mine more most less least many much other another different various several new old
        big small large long short full whole part main general common simple easy hard quick fast slow right wrong left sure true real top bad
        back down over under after before during between through without within against along across still even again already always never ever maybe
        perhaps thank welcome hello dear master madam https http html index
        """)).union(plainWords(TextTools.stop.joined(separator: " ")))

    /// The same for words of two or three letters. "Ann", "IVF" and "hip" are not among them.
    private static let everydayShort = Set("""
        a am an and any app are as ask at ave big bit book box boy bus but buy by can co com cup cut day de del did do due eat eg eg el end est etc eu
        far few fit for fri from fun get go got had has he her hey hi him his how hrs id ie if in inc is it its jan feb mar apr jun jul aug sep oct nov
        dec job kg km kph la le let lot low ltd map me men met min mix mon mph mr mrs ms my net new no nor not now of off oh ok old on one or org our
        out own pay pdf per pm pre put re run sat saw say sea see set she sir six so st sun ten the tie tip to too top tue tv two uk up us usa use utc
        via vs war was way we web wed wet who why win won yes yet you
        """.split { $0.isWhitespace }.map(String.init))

    /// Without accents, "'s" and dates; capitals stay.
    private static func plain(_ text: String) -> String {
        (text.applyingTransform(StringTransform("Any-Latin; Latin-ASCII"), reverse: false) ?? text)
            .replacingOccurrences(of: "(?:n['’]t|['’](?:s|re|ve|ll|d|m))\\b", with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "(?<!\\d)(?:(?:19|20)\\d\\d[-./]\\d{1,2}[-./]\\d{1,2}|\\d{1,2}[-./]\\d{1,2}[-./](?:19|20)\\d\\d)(?!\\d)", with: " ", options: .regularExpression)
    }

    private static func plainWords(_ text: String) -> [String] {
        plain(text).lowercased().split { !$0.isLetter && !$0.isNumber }.map { $0.count > 4 && $0.hasSuffix("s") ? String($0.dropLast()) : String($0) }
    }

    /// Every seven digits in a row of the long numbers, however they are spaced and with or without a country code.
    private static func longNumbers(_ text: String) -> Set<String> {
        Set(RX.all("\\d[\\d\\s().,-]{5,}\\d", plain(text)).flatMap { run -> [String] in
            let digits = Array(run[0].filter(\.isNumber))
            return digits.count < 7 ? [] : (0...(digits.count - 7)).map { String(digits[$0..<($0 + 7)]) }
        })
    }

    /// "85,000" and "85 000" as 85000.
    private static func amounts(_ text: String) -> [String] {
        RX.all("(?<!\\d)\\d{1,3}(?:[,. ]\\d{3})+(?!\\d)", plain(text)).map { $0[0].filter(\.isNumber) }
    }

    private static func parts(_ text: String) -> Set<String> {
        let words = plainWords(text)
        return Set(words).union(zip(words, words.dropFirst()).map { "\($0) \($1)" }).union(longNumbers(text)).union(amounts(text))
    }

    /// Whole words that aren't everyday ones, numbers of four digits or more, and two capitals side by side: "May Low" is a
    /// name. Times and years don't count.
    private static func details(_ text: String) -> Set<String> {
        let words = plainWords(text).filter {
            !everyday.contains($0) && ($0.count > 3 || ($0.count > 1 && !everydayShort.contains($0)))
                && $0.range(of: "^(?:\\d{1,3}|\\d{1,2}[a-z]{1,2}|(?:19|20)\\d\\d)$", options: .regularExpression) == nil
        }
        let names = RX.all("\\b(?=([A-Z][A-Za-z]*)\\.? ([A-Z][A-Za-z]*))", plain(text), options: []).compactMap { m -> String? in
            let pair = plainWords(m[1] + " " + m[2])
            guard pair.count == 2, !pair.allSatisfy(everyday.contains), !TextTools.stop.contains(pair[0]), pair.allSatisfy({ $0.count > 1 }) else { return nil }
            return pair.joined(separator: " ")
        }
        return Set(words).union(names).union(longNumbers(text)).union(amounts(text))
    }

    /// `said`: the owner's words in this request; what he names himself may go.
    static func repeatsDetail(_ sent: String, of earlier: String, said: String) -> Bool {
        !details(earlier).intersection(parts(sent.removingPercentEncoding ?? sent)).subtracting(parts(said)).isEmpty
    }
}

/// Which words point at what is on the screen, and which tools an agent file allows.
extension ActionGate {
    /// Lower case, straight apostrophes, and without the phrases that use "screen" for something else.
    private static func screenWords(_ words: String) -> String {
        var t = words.lowercased().replacingOccurrences(of: "’", with: "'")
        let other = ["screen[ -]?(?:brightness|time(?:out)?|record(?:ing)?|rotation|mirroring|lock|saver|protector|repair|resolution|size)",
                     "brightness\\b[^.?!]{0,30}?\\bscreen",
                     "(?:put|add|move|pin)\\b[^.?!]{0,30}?\\bhome screen",
                     "take (?:a |another )?screen ?shot"]
        for p in other { t = t.replacingOccurrences(of: "\\b\(p)\\b", with: " ", options: .regularExpression) }
        return t
    }

    private static func anyMatch(_ patterns: [String], _ text: String) -> Bool {
        patterns.contains { text.range(of: "\\b" + $0, options: .regularExpression) != nil }
    }

    static func namesScreenshot(_ words: String) -> Bool { anyMatch(["screen[ -]?(?:shot|grab)s?\\b"], screenWords(words)) }

    /// The screen or a screenshot by name. The word "screen" counts
    /// only when something is on it or it is to be looked at, not when the device is to do something with it.
    static func namesScreen(_ words: String) -> Bool {
        let kind = "(?:(?:phone|iphone|lock|home) )?screen\\b"
        return anyMatch([
            "screen[ -]?(?:shot|grab)s?\\b",
            "on[ -]?(?:(?:my|the|this|your) )?\(kind)",
            "(?:look(?:ing)? at|see|read|check|explain|describe|translate|summari[sz]e|help (?:me )?with|what(?:'s| is| does)) (?:my|the|this|your) \(kind)",
            "about this \(kind)",
            "(?:my|the|this) screen (?:says?|shows?|is (?:showing|saying))\\b"
        ], screenWords(words))
    }

    /// Whether the request is about something the owner can see, so the screen goes along.
    static func mentionsScreen(_ words: String) -> Bool {
        if namesScreen(words) { return true }
        let said = screenWords(words).replacingOccurrences(of: "\\bthis and that\\b", with: " ", options: .regularExpression)
        // Words that carry their own content after a colon, a reminder to do something later, and a
        // follow-up to what Alfred just said are not about the screen.
        let not = [":\\s+\\S", "^(?:(?:alfred|please|can you|could you),? +)*remind me to\\b",
                   "^(?:explain that|what does that mean|what do you think (?:of|about) that)[?.! ]*$"]
        if not.contains(where: { said.range(of: $0, options: .regularExpression) != nil }) { return false }
        let it = "(?:this|that|these|those)"
        // A bare "this" must end the thought: "translate this", "read that to me", not "check this Friday".
        let end = "(?= *(?:$|[?.!,]| (?:to|for|into|in|out|aloud|please|saying|with|and)\\b))"
        let stop = "(?= *(?:$|[?.!,]| (?:here|please|in english)\\b))" // nothing more about it follows
        let things = "(?:page|article|website|email|message|text|post|tweet|thread|comment|photo|picture|image|video|chart|graph|diagram|button|error|pop-?up|link|form|menu|paragraph|sentence|word|meme|document|letter|receipt|bill|notification|icon|symbol|sign|recipe|event|app|number)s?"
        let seen = "(?:page|article|email|message|photo|picture|image|chart|graph|diagram|button|error(?: message)?|pop-?up|paragraph|meme)s?"
        let read = "(?:read(?: me)?|translate|summari[sz]e|explain|describe|look at|check)"
        return anyMatch([
            "(?:\(read)|reply to|respond to|answer(?: to)?|solve|proofread|save|add|think (?:of|about)|help me (?:with|understand)|what(?:'s| is| does)|is|does|who (?:sent|wrote|posted)) \(it) (?:(?:news|web|error|last|whole|long|little|big|red|blue|green) )?\(things)\\b(?! office| of (?:my|the)\\b)",
            "\(read) the \(seen)\\b(?=\(end)| (?:on|here|below|above)\\b)", "what does the \(seen) (?:say|mean|do)\\b",
            "what(?:'s| is) (?:in|on) (?:the|this|that) \(seen)\\b\(stop)",
            "(?:\(read)|reply to|respond to|say to|answer(?: to)?|solve|proofread|fix|see|about(?= this)|wrong with|where is|who (?:sent|wrote|posted)) \(it)(?: one)?\(end)",
            "(?:grammar|spelling|typos) (?:in|of|on) this\(stop)", "add (?:this|these) up\\b",
            "read it(?= *(?:$|[?.!,]| (?:out|aloud|to me|please)\\b))", "translate it (?:in)?to \\w+\(stop)",
            "read what(?:'s| is) (?:here|written)\\b", "what(?:'s| is) (?:going on|happening|written) here\\b",
            "what(?:'?s| is| are) \(it)(?= *(?:$|[?.!,]| (?:thing|one|about|here|please)\\b))",
            "what \(it) (?:is|says|means)\(stop)",
            "what does (?:\(it)|it) say\\b", "what does (?:\(it)|it) mean\(stop)",
            "what (?:app|language|song|number|(?:kind|type|sort) of \\w+) is \(it)\(stop)",
            "is this (?:a |an )?(?:scam|spam|phishing|legit|real|fake|safe)\\b", "is that (?:a )?(?:scam|spam|phishing)\\b",
            "is this (?:true|right|correct|a good (?:deal|price))\(stop)", "does (?:this|that) look \\w+\(stop)",
            "how much (?:is this|does this cost)\(stop)",
            "should i (?:click|tap|press|open|buy|accept|sign) \(it)\(stop)",
            "(?:what|where) do i (?:press|tap|click)\(stop)", "how (?:should|do) i (?:reply|respond)\(stop)",
            "(?:answer|solution) here\(stop)",
            "who(?:'?s| is| are) \(it)(?: (?:guy|man|woman|person|people))?(?: in (?:this|the) (?:photo|picture|image|video))?\(stop)",
            "which (?:one should i|of these)\\b(?![^.?!]*\\bor\\b)",
            "which (?:one|answer|option) (?:is|looks) (?:better|best|cheaper|right|correct)\(stop)",
            "which one would you (?:pick|choose|get)\(stop)",
            "what (?:am i|are we) looking at\\b", "what i(?:'m| am) looking at\\b", "what (?:am i seeing|do you see)\(stop)"
        ], said)
    }

    /// The `tools:` entry of an agent file's header. nil (no entry, or "all" alone) is every tool; an entry that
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
        return names == ["all"] ? nil : names
    }
}
