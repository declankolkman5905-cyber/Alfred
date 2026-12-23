import Foundation
import UltronKit

/// A second free AI (Groq, or an OpenRouter ":free" model) for plain questions while Gemini's free limit is used up.
/// Free models may learn from what they get, so it gets the question alone: no tools, history, memories or names.
enum SecondAI {
    static let listAddress = "https://openrouter.ai/api/v1/models"
    /// What LLM.httpError says about a used-up limit; nothing else lets this service in.
    static let usedUp = "is at its usage limit"
    static let gone = "no longer offers the free model chosen in Settings"
    static let privacy = "Free models may learn from what you write to them, and people there may read it."

    static let noneFound = "I found no free model there just now, master."
    static let unreadable = "I couldn't read OpenRouter's list just now, master."
    static let disappeared = "The model you chose is not on the free list any more, master. I haven't taken another one."

    /// Groq counts a question and the room for its answer together, 8,000 tokens a minute on the free plan.
    static let groqBudget = 5_000
    static let groqOutputCap: UInt64 = 2_000
    /// Who offers this model. Groq's names have no ":free", so one of them must never go to OpenRouter, where it charges.
    static func service(of model: String) -> Provider { Provider.groq.models.contains(model) ? .groq : .openrouter }

    /// For tests, which may have no Keychain.
    @TaskLocal static var assumedKey: String?

    /// Only the plain spelling counts; anything else could be charged.
    static func isFreeName(_ model: String) -> Bool {
        model.range(of: "\\A[a-z0-9._-]+/[a-z0-9._-]+:free\\z", options: .regularExpression) != nil && !model.hasPrefix("openrouter/auto")
    }

    /// Somebody's name with "'s", or a word for something personal, on top of what WhoAnswers.fit already refuses.
    static func looksPrivate(_ words: String) -> Bool {
        words.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").range(of:
            "\\b(?!(?:what|who|how|where|why|when)'s\\b)[a-z]+'s\\b|\\b(?:address|phone|birthday|passwords?|salary|bank|account|diagnos[a-z]*|pregnan[a-z]*|illness|surname)\\b",
            options: .regularExpression) != nil
    }

    /// Only WhoAnswers' narrow kinds of everyday question, never the owner's own text after a colon. A name or a
    /// private matter can't be told from any other what, why or how, so those stay with Gemini.
    static func mayGet(_ words: String, names: [String]) -> Bool {
        let asked = names.reduce(words) { $1.isEmpty ? $0 : $0.replacingOccurrences(of: $1, with: "", options: .caseInsensitive) }
        return WhoAnswers.fit(words, names: names) == .everyday && !asked.contains(":") && !looksPrivate(asked)
            // "Why do people like Anna…" starts like a general question.
            && asked.range(of: "\\b[Ww]hy\\b.* \\p{Lu}", options: .regularExpression) == nil
    }

    /// The free models in OpenRouter's list: a ":free" name and every price given as zero. Biggest memory first.
    static func freeModels(_ json: String) -> [String] {
        let list = (Net.json(json) as? [String: Any])?["data"] as? [[String: Any]] ?? []
        func zero(_ v: Any) -> Bool {
            if let s = v as? String { return !s.hasPrefix("-") && Double(s) == 0 }
            guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return false }
            return n.doubleValue == 0
        }
        let free = list.compactMap { m -> (id: String, room: Int)? in
            guard let id = m["id"] as? String, isFreeName(id), let price = m["pricing"] as? [String: Any],
                  price["prompt"] != nil, price["completion"] != nil, price.values.allSatisfy(zero) else { return nil }
            if let out = (m["architecture"] as? [String: Any])?["output_modalities"] as? [String], out != ["text"] { return nil }
            return (id, m["context_length"] as? Int ?? 0)
        }
        return free.sorted { $0.room != $1.room ? $0.room > $1.room : $0.id < $1.id }.map(\.id)
    }

    /// The owner picked a model the list gives as free, so the meter gets its price of 0. A price they entered stays.
    /// Each of Groq's models has a daily limit of its own, so the other one may follow and gets its price too.
    /// Returns why that couldn't be saved.
    @discardableResult
    static func choose(_ model: String) -> String? {
        let service = service(of: model)
        guard service == .groq || isFreeName(model) else { return SpendRules.chargesSentence }
        onMain { Settings.shared.secondModel = model } // the page watches it
        return priceOfZero(service, service == .groq ? Provider.groq.models : [model])
    }
    private static func priceOfZero(_ service: Provider, _ models: [String]) -> String? {
        let prices = Spending.shared.snapshot().prices
        for key in models.map({ Spending.modelKey(service, $0) }) where prices[key] == nil {
            do { try Spending.shared.setPrice(key, ModelPrice(inputMicrosPerMillion: 0, outputMicrosPerMillion: 0)) }
            catch { return (error as? JarvisError)?.message ?? "I couldn't save its price of 0, master. Enter it under Spending." }
        }
        return nil
    }

    /// Groq has only these two jobs, so saving its key asks for them, unless another model was chosen before.
    /// Returns what the owner reads; `facts` tells whether it is true.
    static func groqKeySaved(_ facts: () -> WhoAnswers.Facts = LLM.facts) -> String {
        if let trouble = priceOfZero(.groq, Provider.groq.models) { return trouble }
        if Settings.shared.secondModel.isEmpty {
            if let trouble = choose(Provider.groq.models[0]) { return trouble }
            onMain { Settings.shared.secondAI = true }
        }
        let f = facts()
        if service(of: f.spareModel) == .groq && WhoAnswers.noSpare(f) == nil {
            return "Key saved. When Gemini is used up, Groq now answers plain questions. It also gives second opinions."
        }
        return !f.others ? "Key saved. It stays unused while “Use my other AI services too” is off."
            : "Key saved. Groq now gives second opinions. To let it step in for Gemini, see Who answers what, Second free AI."
    }

    /// Run when the owner opens the setting, and only then. The first model becomes the standard one; a chosen
    /// one is never replaced.
    /// With a Groq key its models come first.
    static func open(groq: Bool = Keychain.has("key.groq"), _ get: () async throws -> (Int, String) = { try await Net.get(listAddress) }) async -> (models: [String], note: String) {
        let own = groq ? Provider.groq.models : [], chosen = Settings.shared.secondModel
        let read = try? await get()
        let list = read.map { $0.0 == 200 ? freeModels($0.1) : [] } ?? [], models = own + list
        if let pick = chosen.isEmpty ? models.first : models.first(where: { $0 == chosen }) { return (models, choose(pick) ?? "") }
        if service(of: chosen) == .groq { return (models, "Groq has no key yet, master. It goes in Settings, under AI brain.") }
        return (models, read?.0 != 200 ? unreadable : list.isEmpty ? noneFound : disappeared)
    }

    static func conversation(_ request: String, stop: ModelChoice.Stop) -> Conversation {
        let c = Conversation(system: LocalBrain.system(callMe: Settings.shared.callMe).replacingOccurrences(of: " /no_think", with: ""),
                             tools: [], stop: stop)
        c.noTools = true
        c.msgs = [LLM.hist("user", request, for: stop.service)]
        return c
    }
}
