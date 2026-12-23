import Foundation
import UltronKit

/// Who answers what: a small local AI for everyday talk, the service in Settings for the rest, Claude for hard research.
/// Pure: no settings, keys, files or network here. It decides who is asked, never what may be done.
enum WhoAnswers {
    /// Everything the rule looks at.
    struct Facts {
        /// The service in Settings and its models.
        var home = Provider.gemini
        var homeModels: [String] = []
        /// "Use my other AI services too"
        var others = true
        var freeOnly = true
        var claudeOn = false
        var localOn = false
        var localModel = ""
        /// The local server has an address that may be used (ServerAddress).
        var localAddress = false
        /// It is refused only because a key is saved for that server.
        var localKeyed = false
        /// The local AI failed twice in a row a moment ago.
        var localRests = false
        /// The screen goes along with every request, which the local AI doesn't get.
        var screenAlways = false
        /// "Second free AI when Gemini is used up" and its model (SecondAI).
        var spareOn = false
        var spareModel = ""
        /// Services with a saved key.
        var keys: Set<Provider> = []
        /// The owner's prices by price key.
        var prices: [String: ModelPrice] = [:]
        /// Price keys for which the spending limit leaves no room.
        var full: Set<String> = []

        func price(_ p: Provider, _ model: String) -> ModelPrice? { prices[Spending.modelKey(p, model)] }
        /// It has a key and a price, and "Only free services" allows it.
        func usable(_ p: Provider, _ model: String) -> Bool {
            guard keys.contains(p), let price = price(p, model) else { return false }
            return !freeOnly || SpendRules.paidRefusal(Spending.modelKey(p, model), price) == nil
        }
    }

    /// What the small local AI may do with a question.
    enum Fit {
        /// It answers first.
        case everyday
        /// It may step in when the others can't answer.
        case plain
        /// It needs a tool, an action, fresh facts, the screen or memories, or it is not clear that it doesn't.
        case more
    }

    // MARK: the rule

    static func route(_ kind: ModelChoice.Kind, _ fit: Fit, _ f: Facts) -> [ModelChoice.Stop] {
        var stops: [ModelChoice.Stop]
        let strong = f.homeModels.first.map { f.home.strong.contains($0) } ?? false
        if kind == .hard && !strong && noClaude(f) == nil, let model = Provider.anthropic.hardModel {
            stops = withFallbacks(ModelChoice.Stop(service: .anthropic, models: [model], kind: .hard), f)
        } else {
            stops = withFallbacks(home(kind, f), f)
        }
        // Right after Gemini; Agent.run asks it only when Gemini's limit is used up.
        if fit != .more, noSpare(f) == nil, let i = stops.lastIndex(where: { $0.service == .gemini }) {
            let service = SecondAI.service(of: f.spareModel)
            // Each of Groq's models has a daily limit of its own. Only those that cost nothing.
            let more = service == .groq ? Provider.groq.models.filter { $0 != f.spareModel && f.price(.groq, $0) == ModelPrice(inputMicrosPerMillion: 0, outputMicrosPerMillion: 0) } : []
            stops.insert(ModelChoice.Stop(service: service, models: [f.spareModel] + more, kind: .spare), at: i + 1)
        }
        guard fit != .more, noLocal(f) == nil else { return stops }
        let local = ModelChoice.Stop(service: .custom, models: [f.localModel], kind: .local)
        // It costs nothing, so it may also come last.
        if fit == .everyday && kind == .everyday { stops.insert(local, at: 0) } else { stops.append(local) }
        return stops
    }

    /// `first`, then the service in Settings, then the others: each only when it costs no more than the one before it.
    /// Claude is never among them, unless it is the one in Settings.
    static func withFallbacks(_ first: ModelChoice.Stop, _ f: Facts) -> [ModelChoice.Stop] {
        var stops = [first]
        var last = cheapest(first, f)
        func add(_ s: ModelChoice.Stop) {
            guard let m = s.models.first, let price = f.price(s.service, m), costsNoMore(price, than: last) else { return }
            stops.append(s)
            last = cheapest(s, f)
        }
        if first.service != f.home { add(home(.fallback, f)) } else if first.models != home(.everyday, f).models { add(home(.everyday, f)) }
        guard f.others else { return stops }
        for p in ModelChoice.order where p != f.home && p != first.service && p != .anthropic {
            let model = p.models[0]
            if f.usable(p, model) && !f.full.contains(Spending.modelKey(p, model)) { add(ModelChoice.Stop(service: p, models: [model], kind: .fallback)) }
        }
        return stops
    }

    /// The service in Settings. A model that costs more than the one before it is left out; one without a price is never charged.
    static func home(_ kind: ModelChoice.Kind, _ f: Facts) -> ModelChoice.Stop {
        var last: ModelPrice?
        let models = f.homeModels.filter { m in
            guard let price = f.price(f.home, m) else { return true }
            if let last, !costsNoMore(price, than: last) { return false }
            last = price
            return true
        }
        return ModelChoice.Stop(service: f.home, models: models, kind: kind)
    }

    /// The price of the last model a stop tries. Unknown counts as free, so that nothing that charges follows it.
    private static func cheapest(_ s: ModelChoice.Stop, _ f: Facts) -> ModelPrice {
        s.models.compactMap { f.price(s.service, $0) }.last ?? ModelPrice(inputMicrosPerMillion: 0, outputMicrosPerMillion: 0)
    }

    static func costsNoMore(_ a: ModelPrice, than b: ModelPrice) -> Bool {
        a.inputMicrosPerMillion <= b.inputMicrosPerMillion && a.outputMicrosPerMillion <= b.outputMicrosPerMillion
    }

    /// Price keys for which the spending limit leaves no room for one long answer. `room`: what may still be spent; nil when all calls are refused.
    static func full(_ prices: [String: ModelPrice], room: Double?) -> Set<String> {
        guard let room else { return Set(prices.keys) }
        return Set(prices.filter { _, p in
            let worst = (Double(p.inputMicrosPerMillion) * 40_000 + Double(p.outputMicrosPerMillion) * Double(SpendEstimate.anthropicHardOutputCap)) / 1_000_000
            return worst > 0 && worst > room
        }.keys)
    }

    // MARK: why not

    static let othersOff = "“Use my other AI services too” is off"

    /// Why Claude doesn't get the hard questions, as words after "because"; nil when it does.
    static func noClaude(_ f: Facts) -> String? {
        guard let model = Provider.anthropic.hardModel else { return "Claude is off" }
        if !f.claudeOn { return "Claude is off" }
        if !f.others && f.home != .anthropic { return othersOff }
        if f.freeOnly { return "only free services are allowed" }
        if !f.keys.contains(.anthropic) { return "Claude has no key yet" }
        if f.price(.anthropic, model) == nil { return "Claude has no price yet" }
        return f.full.contains(Spending.modelKey(.anthropic, model)) ? "the spending limit is not set or leaves no room for Claude" : nil
    }

    /// The same for the small local AI and everyday talk. It has to be free.
    static func noLocal(_ f: Facts) -> String? {
        if !f.localOn { return "the small local AI is off" }
        if f.home == .custom { return "your own server already answers everything" }
        if !f.others { return othersOff }
        if f.screenAlways { return "Alfred is set to always look at the screen" }
        if f.localModel.isEmpty { return "the small local AI has no model name yet" }
        if f.localKeyed { return "a key is saved for “Other”, so its address needs https, or remove that key" }
        if !f.localAddress { return "the address of the small local AI is missing or not allowed" }
        guard let price = f.price(.custom, f.localModel) else { return "the small local AI has no price yet. Enter 0 under Spending" }
        if price.inputMicrosPerMillion > 0 || price.outputMicrosPerMillion > 0 { return "the small local AI has a price above 0" }
        if f.full.contains(Spending.modelKey(.custom, f.localModel)) { return "the spending limit is not set or has stopped all calls" }
        return f.localRests ? "the small local AI failed twice and rests for five minutes" : nil
    }

    /// The same for the second free AI. Its model has to be a free one with a price of 0.
    static func noSpare(_ f: Facts) -> String? {
        if !f.spareOn { return "it is off" }
        if f.home != .gemini { return "Gemini is not the service in Settings" }
        if !f.others { return othersOff }
        if f.spareModel.isEmpty { return "no free model is chosen yet" }
        let service = SecondAI.service(of: f.spareModel)
        if !f.keys.contains(service) { return "\(service.short) has no key yet" }
        if service != .groq && !SecondAI.isFreeName(f.spareModel) { return "its model is not a free one" }
        guard let price = f.price(service, f.spareModel) else { return "its model has no price yet. Enter 0 under Spending" }
        if price.inputMicrosPerMillion > 0 || price.outputMicrosPerMillion > 0 { return "its model has a price above 0" }
        return f.full.contains(Spending.modelKey(service, f.spareModel)) ? "the spending limit is not set or has stopped all calls" : nil
    }

    /// The lines in Settings.
    static func lines(_ f: Facts) -> [String] {
        let home = f.home.short
        let trouble = f.home != .custom && !f.keys.contains(f.home) ? ", but it has no key yet"
            : !f.homeModels.contains { f.price(f.home, $0) != nil } ? ", but it has no price yet"
            : f.freeOnly && !f.homeModels.contains { m in f.price(f.home, m).map { SpendRules.paidRefusal(Spending.modelKey(f.home, m), $0) == nil } ?? false }
            ? ", but it charges and only free services are allowed" : ""
        let everyday = noLocal(f), hard = route(.hard, .more, f)[0]
        let spare = !f.spareOn ? [] : ["When Gemini is used up: " + (noSpare(f).map { "nobody else, because \($0)." } ?? "\(SecondAI.service(of: f.spareModel).short), for plain questions.")]
        return [
            "Everyday talk: " + (everyday.map { "\(home), because \($0)." } ?? "the small local AI."),
            "Questions and tasks: \(home)\(trouble).",
            "Hard research: " + (hard.service == .anthropic ? "Claude." : "\(home), because \(noClaude(f) ?? "it is chosen above")."),
        ] + spare
    }

    // MARK: the owner's words

    /// Only clear words count as everyday; anything else goes to the service in Settings, which has the tools.
    static func fit(_ words: String, names: [String]) -> Fit {
        var t = words.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let lead = (names.map { $0.lowercased() } + ["hey", "please", "can you", "could you", "would you"]).filter { !$0.isEmpty }
        while let w = lead.first(where: { t.hasPrefix($0 + " ") || t.hasPrefix($0 + ",") }) {
            t = String(t.dropFirst(w.count).drop { $0 == " " || $0 == "," })
        }
        // "How are you, Alfred?"
        while let last = t.last, " ,.!?".contains(last) { t.removeLast() }
        if let w = lead.first(where: { t.hasSuffix(" " + $0) }) { t = String(t.dropLast(w.count + 1)) }
        func has(_ pattern: String) -> Bool { t.range(of: pattern, options: .regularExpression) != nil }
        if has("^(?:\(greetings))[ ,.!?]*$") { return .everyday }
        guard !t.isEmpty, t.count <= 400, words.filter({ $0 == "?" }).count <= 1, !has("\\b(?:\(acts))\\b"), !has("https?:|www\\.|@") else { return .more }
        // What follows the colon is the owner's own text to work on, not a question about now or about them.
        if has("^(?:rephrase|reword|rewrite|say)(?: (?:this|the following|it))?(?: (?:sentence|text))?(?: (?:more )?(?:politely|nicely|formally|simply|shorter))? ?: ?\\S") { return .everyday }
        for start in ["tell me ", "how do you "] where t.hasPrefix(start) { t.removeFirst(start.count) }
        // A second part may ask for anything.
        guard !has("\\b(?:then|and)\\b|[,;.!?] *[a-z]") else { return .more }
        guard t.split(separator: " ").count <= 16, !has("\\b(?:\(refers))\\b"), !has("\\b(?:\(fresh))\\b"), !has("[0-9:]") else { return .more }
        if has("^(?:\(facts))") { return .everyday }
        return has("^(?:what|which|who|why|how|explain|describe|compare)\\b") ? .plain : .more
    }

    private static let greetings = "hello(?: there)?|hi(?: there)?|good (?:morning|afternoon|evening|night)|thanks a lot|thank you (?:very|so) much|well done|good job"
        + "|how are you(?: doing)?(?: today)?|how do you do|nice to meet you|sleep well|you are (?:very )?(?:kind|funny)|you're (?:very )?(?:kind|funny)|(?:tell me |i want )?(?:a|another) joke"
    private static let facts = "(?:a|another) (?:\\w+ )?(?:joke|pun|fun fact|tongue twister|limerick)\\b"
        + "|what(?:'s| is| are| was) (?:the |a |another )?(?:capital|opposite|plural|past tense|chemical symbol) (?:of|for) (?:the )?[a-z'-]+(?: [a-z'-]+){0,2}$"
        // Only one word: "the letter from school" is something of the owner's.
        + "|what(?:'s| is| are| was) (?:the |a |another )?(?:meaning|definition|synonym|antonym|word) (?:of|for) (?:an? )?[a-z'-]+$"
        + "|what(?:'s| is) an? [a-z-]+(?: [a-z-]+)?[ ?.]*$|what does [a-z'\"-]+(?: [a-z'\"-]+)? mean[ ?.]*$|what rhymes with |(?:define|spell) (?:an? )?[a-z'-]+$"
        + "|who (?:wrote|painted|invented|discovered|composed) |how many [a-z]+ (?:are there |are |does |do )?(?:in|on|has|have|make) an? "
        + "|why (?:is|are) (?:the )?(?:sky|sea|ocean|grass|snow|blood|leaves|clouds|rainbows?)\\b|why do (?:cats|dogs|birds|people|bees|stars|leaves) "
    /// Something to do, or something of the owner's to look at.
    private static let acts = "call|ring|text|texts|send|message|messages|e-?mail|emails|mail|remind|reminders?|remember|forget|set|timers?|alarms?|play|pause|open|close|turn|switch|share|start|stop|add|create|schedule"
        + "|book|order|buy|save|notes?|delete|remove|cancel|search|look|find|google|browse|read|check|show|navigate|directions|copy|paste|clipboard|run|shortcuts?|agents?|download"
        + "|files?|folders?|photos?|pictures?|images?|videos?|screen|screenshots?|documents?|pdf|reports?|links?|website|page|calendar|appointments?|meetings?|events?|contacts?|lists?|briefing|agenda"
        + "|camera|music|songs?|brightness|flashlight|torch|battery|location|research|debug|code|program|script|password|pin|wake|whatsapp|wi-?fi|letters?"
    /// Points at the owner, at somebody they know, or at something said before.
    private static let refers = "me|my|mine|our|ours|i|i'm|i'll|i've|i'd|we|us|he|she|they|him|her|his|their|them|it|its|it's|that|this|these|those|here|there's|again|earlier|before|more|else|continue|go on|you|your"
        + "|mum|mom|dad|wife|husband|boss|brother|sister|friend|and then|also|instead"
    /// Changes with time or place.
    private static let fresh = "now|today|tonight|tomorrow|yesterday|current|currently|latest|recent|recently|newest|new|news|headlines?|weather|forecast|temperature|rain|raining|price|prices|cost|costs|worth|stocks?|shares?|bitcoin"
        + "|scores?|match|game|won|win|winner|president|minister|king|queen|pope|ceo|mayor|leader|champion|open|hours|near|nearby|nearest|closest|local|time|date|day|year|week|month|season|still|yet|population|richest"
        + "|good|best|better|cheap|cheapest|safe|dose|dosage|medicine|symptoms?|legal|law|tax|traffic|train|flight|status"
}
