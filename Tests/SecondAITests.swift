import XCTest
import UltronKit
@testable import Jarvis

/// The second free AI, for when Gemini's free limit is used up.
final class SecondAITests: XCTestCase {
    private typealias Stop = ModelChoice.Stop
    private let zero = ModelPrice(inputMicrosPerMillion: 0, outputMicrosPerMillion: 0)
    private let free = "meta-llama/llama-3.3-70b-instruct:free"
    private let groq = Provider.groq.models
    private var was: (Bool, String, Bool, String)!

    override func setUp() {
        let s = Settings.shared
        was = (s.secondAI, s.secondModel, s.freeOnly, s.providerRaw)
        (s.secondAI, s.secondModel, s.freeOnly, s.providerRaw) = (false, "", true, "gemini")
        LocalBrain.note(failed: false)
        forgetPrices()
    }
    override func tearDown() {
        let s = Settings.shared
        (s.secondAI, s.secondModel, s.freeOnly, s.providerRaw) = was
        forgetPrices()
    }
    private func forgetPrices() {
        for m in [free, "a/big:free", "openrouter/auto"] { _ = try? Spending.shared.setPrice(Spending.modelKey(.openrouter, m), nil) }
        for m in groq { _ = try? Spending.shared.setPrice(Spending.modelKey(.groq, m), nil) }
    }

    private func facts(_ change: (inout WhoAnswers.Facts) -> Void = { _ in }) -> WhoAnswers.Facts {
        var f = WhoAnswers.Facts(home: .gemini, homeModels: ["g"], others: true, freeOnly: true, spareOn: true, spareModel: free, keys: [.gemini, .openrouter],
                                 prices: ["gemini:g": zero, "openrouter:" + free: zero])
        change(&f)
        return f
    }
    private func kinds(_ words: String, _ f: WhoAnswers.Facts, more: Bool = false) -> [ModelChoice.Kind] {
        guard case .go(let stops) = ModelChoice.plan(words, names: ["alfred"], facts: f, more: more, last: nil) else { return [] }
        return stops.map(\.kind)
    }

    func testOnlyThePlainFreeSpellingIsAFreeName() {
        XCTAssertTrue(SecondAI.isFreeName(free))
        for m in ["openrouter/auto", "openrouter/auto:free", "meta/llama", "meta/llama:FREE", "meta/llama:Free", "META/llama:free", "meta/llama:free ",
                  " meta/llama:free", "meta/llama :free", "meta/llama:free\n", "meta/llama:free:online", "meta/llama:free-x", "meta:free/llama",
                  "meta/llama-free", "meta/llama:freed", "llama:free", "meta/:free", ":free", "", "meta/llama:ｆree", "a/b:online:free"] {
            XCTAssertFalse(SecondAI.isFreeName(m), m)
        }
    }

    func testTheListShowsOnlyModelsThatCostNothingAtAll() {
        func entry(_ id: String, _ pricing: String, _ more: String = "") -> String { "{\"id\":\"\(id)\",\"pricing\":\(pricing)\(more)}" }
        let ok = "{\"prompt\":\"0\",\"completion\":\"0\"}"
        let list = [entry("a/small:free", ok, ",\"context_length\":10"), entry("a/big:free", "{\"prompt\":\"0.0\",\"completion\":0,\"request\":\"0\"}", ",\"context_length\":99"),
                    entry("a/paid", ok), entry("openrouter/auto", "{\"prompt\":\"-1\",\"completion\":\"-1\"}"),
                    entry("b/nocompletion:free", "{\"prompt\":\"0\"}"), entry("b/noprompt:free", "{\"completion\":\"0\"}"), entry("b/empty:free", "{}"),
                    "{\"id\":\"b/none:free\"}", entry("b/nullprices:free", "null"), entry("b/null:free", "{\"prompt\":null,\"completion\":\"0\"}"),
                    entry("b/negative:free", "{\"prompt\":\"-1\",\"completion\":\"0\"}"), entry("b/dear:free", "{\"prompt\":\"0\",\"completion\":\"0.000001\"}"),
                    entry("b/request:free", "{\"prompt\":\"0\",\"completion\":\"0\",\"request\":\"0.01\"}"), entry("b/words:free", "{\"prompt\":\"free\",\"completion\":\"0\"}"),
                    entry("b/bool:free", "{\"prompt\":false,\"completion\":\"0\"}"), entry("b/picture:free", ok, ",\"architecture\":{\"output_modalities\":[\"image\"]}")]
        XCTAssertEqual(SecondAI.freeModels("{\"data\":[\(list.joined(separator: ","))]}"), ["a/big:free", "a/small:free"])
        for bad in ["", "[]", "{}", "{\"data\":null}", "<html>"] { XCTAssertEqual(SecondAI.freeModels(bad), [], bad) }
    }

    func testOpeningTheSettingPicksAStandardAndNeverReplacesAChosenOne() async {
        let body = "{\"data\":[{\"id\":\"a/big:free\",\"pricing\":{\"prompt\":\"0\",\"completion\":\"0\"}}]}"
        let first = await SecondAI.open { (200, body) }
        XCTAssertEqual(first.models, ["a/big:free"])
        XCTAssertEqual(Settings.shared.secondModel, "a/big:free")
        Settings.shared.secondModel = free
        let second = await SecondAI.open { (200, body) }
        XCTAssertEqual(second.note, SecondAI.disappeared)
        XCTAssertEqual(Settings.shared.secondModel, free)
        let none = await SecondAI.open { (200, "{\"data\":[]}") }
        XCTAssertEqual(none.note, SecondAI.noneFound)
        let down = await SecondAI.open { (500, body) }
        XCTAssertEqual(down.note, SecondAI.unreadable)
        XCTAssertEqual(SecondAI.choose("openrouter/auto"), SpendRules.chargesSentence)
        XCTAssertEqual(Settings.shared.secondModel, free)
    }

    func testOnlyAPlainQuestionMayReachItAndOnlyWhenAllIsThere() {
        XCTAssertEqual(kinds("What is a quark?", facts()), [.everyday, .spare])
        XCTAssertEqual(kinds("Who wrote Emma?", facts()), [.everyday, .spare])
        for w in ["What's on my calendar?", "Remind me to call Mum", "Who is in my contacts?", "What did I tell you?", "What is Anna's address?",
                  "What is a phone number for Anna?", "Why is Peter's car red?", "What is that?", "Do the thing"] {
            XCTAssertFalse(kinds(w, facts()).contains(.spare), w)
        }
        XCTAssertFalse(kinds("What is a quark?", facts(), more: true).contains(.spare), "a picture or the screen goes along")
        let missing: [(inout WhoAnswers.Facts) -> Void] = [
            { $0.spareOn = false }, { $0.keys = [.gemini] }, { $0.spareModel = "" }, { $0.spareModel = "openrouter/auto"; $0.prices["openrouter:openrouter/auto"] = self.zero },
            { $0.prices["openrouter:" + self.free] = nil }, { $0.prices["openrouter:" + self.free] = ModelPrice(inputMicrosPerMillion: 1, outputMicrosPerMillion: 0) },
            { $0.others = false }, { $0.home = .anthropic }, { $0.full = ["openrouter:" + self.free] }]
        for (i, change) in missing.enumerated() {
            let f = facts(change)
            XCTAssertFalse(kinds("What is a quark?", f).contains(.spare), "\(i)")
            XCTAssertNotNil(WhoAnswers.noSpare(f), "\(i)")
        }
    }

    func testTheOwnersOwnTextAndQuestionsAboutPeopleAreNotSent() {
        for w in ["Rephrase this: I was told I have HIV and my wife does not know", "Say: Emma has cancer",
                  "Rewrite this politely: John, you still owe 4000 pounds for the flat at 12 Elm Street",
                  "Say this nicely: Anna, we are letting you go on Friday", "Why is Anna Kowalska seeing a psychiatrist?",
                  "Why was John Smith fired from Acme?", "What should Sarah Jones do about being fired", "What helps John Miller with depression",
                  "Why did anna leave tom", "Why do people like Anna Kowalska see a psychiatrist?"] {
            XCTAssertFalse(kinds(w, facts()).contains(.spare), w)
        }
        for w in ["What does ephemeral mean?", "Alfred, why is the sky blue, Alfred?"] { XCTAssertTrue(kinds(w, facts()).contains(.spare), w) }
    }

    func testTheSecondModelHasARowUnderSpending() {
        let rows = { (keys: Set<Provider>) in ModelChoice.priced(home: .gemini, homeModels: ["g"], keys: keys, spare: self.free).map(\.1) }
        XCTAssertTrue(rows([.openrouter]).contains(free))
        XCTAssertFalse(rows([]).contains(free))
    }

    func testTheModelIsSetOnTheMainThread() async {
        var onMain: [Bool] = []
        let watch = Settings.shared.objectWillChange.sink { onMain.append(Thread.isMainThread) }
        defer { watch.cancel() }
        let body = "{\"data\":[{\"id\":\"a/big:free\",\"pricing\":{\"prompt\":\"0\",\"completion\":\"0\"}}]}"
        await Task.detached { _ = await SecondAI.open { (200, body) } }.value
        XCTAssertFalse(onMain.isEmpty)
        XCTAssertFalse(onMain.contains(false))
    }

    @MainActor func testALimitOnAnEarlierGeminiModelStillLetsItIn() async throws {
        let models = ["spare-test-a", "spare-test-b"]
        UsageToday.shared.forgetRests(.gemini)
        defer { UsageToday.shared.forgetRests(.gemini) }
        // The first is at its limit; the last one tried is only overloaded, and LLM.call throws that through restated.
        _ = try await UsageToday.shared.counted(.gemini, models[0]) { (429, Data("quota".utf8)) }
        let last = UsageToday.shared.restated(LLM.httpError(503, "", "Gemini"), .gemini, models)
        let out = try await run(Seen(), gemini: last)
        XCTAssertTrue(out.text.hasPrefix("Gemini is at its usage limit, so OpenRouter answered"), out.text)
    }

    @MainActor func testTheSecondAIsOwnErrorDoesNotHideTheLimit() async {
        do {
            _ = try await run(Seen(), gemini: LLM.httpError(429, "quota", "Gemini"), spare: LLM.httpError(400, "bad", "OpenRouter"))
            XCTFail("no error")
        } catch {
            XCTAssertTrue((error as? JarvisError)?.message.contains("Gemini is at its usage limit") == true, "\(error)")
        }
    }

    func testSettingsSayWhetherItStepsIn() {
        XCTAssertEqual(WhoAnswers.lines(facts()).last, "When Gemini is used up: OpenRouter, for plain questions.")
        XCTAssertEqual(WhoAnswers.lines(facts { $0.keys = [.gemini] }).last, "When Gemini is used up: nobody else, because OpenRouter has no key yet.")
        XCTAssertEqual(WhoAnswers.lines(facts { $0.spareOn = false }).count, 3)
    }

    private final class Seen { var asked: [Provider] = []; var sent = ""; var tools = -1 }

    @MainActor private func run(_ seen: Seen, gemini: Error, spare: Error? = nil) async throws -> AgentOutcome {
        let route = [Stop(service: .custom, models: ["l"], kind: .local), Stop(service: .gemini, models: ["g"]),
                     Stop(service: .openrouter, models: [free], kind: .spare)]
        return try await Agent.run("What is a quark?", session: ToolSession(), route: route) { c in
            seen.asked.append(c.stop.service)
            if c.stop.kind == .local { return LLMReply(text: "", calls: []) }
            if c.stop.service == .gemini { throw gemini }
            (seen.sent, seen.tools) = (c.system + "\(c.msgs)", c.noTools ? c.tools.count : -1)
            if let spare { throw spare }
            return LLMReply(text: "A tiny particle.", calls: [])
        }
    }

    @MainActor func testItFollowsGeminiOnlyWhenTheLimitIsUsedUpAndGetsTheQuestionAlone() async throws {
        let s = Settings.shared, store = MemoryStore.shared, facts = store.facts, was = (s.callMe, s.homeCity, s.shareContextWithAI)
        store.clearHistory()
        defer { store.facts = facts; store.clearHistory(); (s.callMe, s.homeCity, s.shareContextWithAI) = was }
        (s.callMe, s.homeCity, s.shareContextWithAI) = ("Zelda", "Springfield", true)
        store.facts = [Fact(text: "The hint is Rex", date: Date())]
        store.addTurn("Hello", "Good day, Fido", outside: false, service: .gemini, isPrivate: false, memories: false)

        let seen = Seen(), out = try await run(seen, gemini: LLM.httpError(429, "quota", "Gemini"))
        XCTAssertEqual(seen.asked, [.custom, .gemini, .openrouter])
        XCTAssertTrue(out.text.hasPrefix("Gemini is at its usage limit, so OpenRouter answered"), out.text)
        XCTAssertFalse(out.isPrivate)
        XCTAssertEqual(seen.tools, 0)
        for secret in ["Zelda", "Springfield", "Rex", "Fido", "Hello"] { XCTAssertFalse(seen.sent.contains(secret), secret) }

        for status in [500, 404, 401] {
            let other = Seen()
            _ = try? await run(other, gemini: LLM.httpError(status, "", "Gemini"))
            XCTAssertEqual(other.asked, [.custom, .gemini], "\(status)")
        }
        do {
            _ = try await run(Seen(), gemini: LLM.httpError(429, "quota", "Gemini"), spare: LLM.httpError(404, "", "OpenRouter"))
            XCTFail("no error")
        } catch {
            XCTAssertTrue((error as? JarvisError)?.message.contains("OpenRouter " + SecondAI.gone) == true, "\(error)")
        }
    }

    func testAPaidNameIsStoppedRightBeforeSending() async {
        for (freeOnly, kind) in [(true, ModelChoice.Kind.spare), (false, .spare), (true, .everyday)] {
            Settings.shared.freeOnly = freeOnly
            let c = Conversation(system: "s", tools: [], stop: Stop(service: .openrouter, models: ["openrouter/auto"], kind: kind))
            c.noTools = true
            do { _ = try await SecondAI.$assumedKey.withValue("test-key") { try await LLM.call(c) }; XCTFail("sent") }
            catch { XCTAssertEqual((error as? JarvisError)?.message, SpendRules.chargesSentence, "\(freeOnly) \(kind)") }
        }
    }

    // MARK: Groq

    private func groqFacts(_ change: (inout WhoAnswers.Facts) -> Void = { _ in }) -> WhoAnswers.Facts {
        facts { f in
            f.spareModel = self.groq[0]
            f.keys = [.gemini, .groq]
            for m in self.groq { f.prices["groq:" + m] = self.zero }
            change(&f)
        }
    }

    func testGroqStepsInWithEveryModelThatCostsNothing() {
        guard case .go(let stops) = ModelChoice.plan("What is a quark?", names: ["alfred"], facts: groqFacts(), last: nil) else { return XCTFail("no route") }
        XCTAssertEqual(stops.last, Stop(service: .groq, models: groq, kind: .spare))
        let dear = groqFacts { $0.prices["groq:" + self.groq[1]] = ModelPrice(inputMicrosPerMillion: 1, outputMicrosPerMillion: 0) }
        guard case .go(let fewer) = ModelChoice.plan("What is a quark?", names: ["alfred"], facts: dear, last: nil) else { return XCTFail("no route") }
        XCTAssertEqual(fewer.last, Stop(service: .groq, models: [groq[0]], kind: .spare))
        XCTAssertFalse(kinds("What's on my calendar?", groqFacts()).contains(.spare))
        XCTAssertEqual(WhoAnswers.lines(groqFacts()).last, "When Gemini is used up: Groq, for plain questions.")
        // An OpenRouter key alone must not let a Groq name out: OpenRouter charges for it.
        let none = groqFacts { $0.keys = [.gemini, .openrouter] }
        XCTAssertFalse(kinds("What is a quark?", none).contains(.spare))
        XCTAssertEqual(WhoAnswers.noSpare(none), "Groq has no key yet")
    }

    func testGroqNeverTakesOverWithTheTools() {
        for w in ["What's on my calendar?", "Remind me to call Mum", "Think hard about my budget"] {
            guard case .go(let stops) = ModelChoice.plan(w, names: ["alfred"], facts: groqFacts(), last: nil) else { return XCTFail(w) }
            XCTAssertFalse(stops.contains { $0.service == .groq }, w)
        }
    }

    func testASecondOpinionIsFreeWithAGroqKey() {
        func plan(_ f: WhoAnswers.Facts, more: Bool = false, isPrivate: Bool = false) -> ModelChoice.Plan {
            ModelChoice.plan("Get a second opinion", names: ["alfred"], facts: f, more: more, last: (service: .gemini, isPrivate: isPrivate))
        }
        XCTAssertEqual(plan(groqFacts { $0.spareOn = false }), .go([Stop(service: .groq, models: [groq[0]], kind: .opinion)]))
        for (i, p) in [plan(groqFacts { $0.keys = [.gemini] }), plan(groqFacts { $0.others = false }), plan(groqFacts { $0.prices["groq:" + self.groq[0]] = nil }),
                       plan(groqFacts(), more: true), plan(groqFacts(), isPrivate: true)].enumerated() {
            guard case .say = p else { XCTFail("\(i)"); continue }
        }
    }

    func testTheGroqKeyIsEnoughToBeginAndNeverReplacesAChosenModel() async {
        let s = Settings.shared
        let first = await SecondAI.open(groq: true) { (500, "") }
        XCTAssertEqual(first.models, groq)
        XCTAssertEqual(first.note, "")
        XCTAssertEqual(s.secondModel, groq[0])
        let gone = await SecondAI.open(groq: false) { (500, "") }
        XCTAssertTrue(gone.note.contains("Groq has no key yet"), gone.note)
        XCTAssertEqual(s.secondModel, groq[0])

        (s.secondModel, s.secondAI) = ("", false)
        forgetPrices()
        let live = { self.groqFacts { $0.spareOn = s.secondAI; $0.spareModel = s.secondModel } }
        XCTAssertTrue(SecondAI.groqKeySaved(live).contains("Groq now answers plain questions"))
        XCTAssertTrue(s.secondAI)
        XCTAssertEqual(s.secondModel, groq[0])

        (s.secondModel, s.secondAI) = (free, false)
        XCTAssertTrue(SecondAI.groqKeySaved(live).contains("To let it step in for Gemini"))
        XCTAssertEqual(s.secondModel, free)
        XCTAssertFalse(s.secondAI, "switched off by the owner stays off")
    }

    func testGroqsPricesHaveRowsAndItsFreeLimitIsKept() {
        XCTAssertTrue(SpendingSection.brains { $0 == .groq }.contains(.groq))
        let rows = ModelChoice.priced(home: .gemini, homeModels: ["g"], keys: [.groq], spare: groq[0]).filter { $0.0 == .groq }.map(\.1)
        XCTAssertEqual(rows, groq)
        let budget = ContextBudget.budget(service: .groq, models: groq, local: false, small: 0)
        XCTAssertLessThan(budget + Int(SecondAI.groqOutputCap), 8_000)
    }
}
