import XCTest
import UltronKit
@testable import Jarvis

/// Which AI service answers, and what may go along.
final class ModelChoiceTests: XCTestCase {
    private typealias Stop = ModelChoice.Stop
    private let models = ["gemini-flash-latest", "gemini-3.8-flash"]

    private func plan(_ words: String, home: Provider = .gemini, others: Bool = true, last: (Provider, Bool)? = nil,
                      freeOnly: Bool = false, claudeOn: Bool = true, priced: Set<String> = ["claude-haiku-5-5", "claude-sonnet-5-6"]) -> ModelChoice.Plan {
        var f = WhoAnswers.Facts(home: home, homeModels: home == .gemini ? models : home.models, others: others, freeOnly: freeOnly, claudeOn: claudeOn, keys: Set(Provider.allCases))
        // Gemini is free, the others charge.
        for m in models { f.prices["gemini:" + m] = ModelPrice(inputMicrosPerMillion: 0, outputMicrosPerMillion: 0) }
        for p in [Provider.anthropic, .openai, .openrouter] {
            for m in priced where m.hasPrefix("claude") == (p == .anthropic) {
                f.prices[Spending.modelKey(p, m)] = m.contains("sonnet") ? ModelPrice(inputMicrosPerMillion: 3, outputMicrosPerMillion: 15) : ModelPrice(inputMicrosPerMillion: 1, outputMicrosPerMillion: 5)
            }
        }
        return ModelChoice.plan(words, names: ["alfred"], facts: f, last: last.map { (service: $0.0, isPrivate: $0.1) })
    }
    private func said(_ p: ModelChoice.Plan) -> String? { if case .say(let s) = p { return s } else { return nil } }

    func testOnlyFreeServicesKeepsEveryQuestionWithTheFreeOne() {
        XCTAssertEqual(plan("Hello", freeOnly: true, priced: []), .go([Stop(service: .gemini, models: models)]))
        XCTAssertEqual(plan("Think hard about chess", freeOnly: true, priced: []), .go([Stop(service: .gemini, models: models, kind: .hard)]))
        XCTAssertTrue(said(plan("Ask Claude about tea", freeOnly: true, priced: []))?.contains("charges for every question") == true)
        XCTAssertTrue(said(plan("What does ChatGPT think?", freeOnly: true, priced: []))?.contains("only free services") == true)
        XCTAssertTrue(said(plan("Second opinion", freeOnly: true, priced: []))?.contains("no other free AI service") == true)
    }

    func testAServiceThatChargesIsRefusedByTheMeterItself() throws {
        let zero = ModelPrice(inputMicrosPerMillion: 0, outputMicrosPerMillion: 0), some = ModelPrice(inputMicrosPerMillion: 1, outputMicrosPerMillion: 0)
        for key in ["anthropic:claude-haiku-5-5", "openai:gpt-5.4-mini", "openrouter:openrouter/auto", "voice:openai:x", "voice:bland:x", "new:x"] {
            XCTAssertEqual(SpendRules.paidRefusal(key, zero)?.message, SpendRules.chargesSentence, key)
        }
        for key in ["gemini:gemini-flash-latest", "custom:llama", "openrouter:some/model:free", "voice:gemini:x", "voice:elevenlabs:x"] {
            XCTAssertNil(SpendRules.paidRefusal(key, zero), key)
            XCTAssertNil(SpendRules.paidRefusal(key, nil), key)
            XCTAssertEqual(SpendRules.paidRefusal(key, some)?.message, SpendRules.notFreeSentence, key)
        }
        // The switch itself, on the way every call takes.
        let was = Settings.shared.freeOnly
        defer { Settings.shared.freeOnly = was }
        func refused() -> String? {
            do { Spending.shared.abandon(try Spending.shared.begin(model: "anthropic:claude-haiku-5-5", inputTokens: 1)); return nil } catch { return error.localizedDescription }
        }
        Settings.shared.freeOnly = true
        XCTAssertEqual(refused(), SpendRules.chargesSentence)
        checkPaidVoiceIsRefused()
        Settings.shared.freeOnly = false
        XCTAssertFalse(refused() == SpendRules.chargesSentence)
    }
    private func checkPaidVoiceIsRefused() {
        do { Spending.shared.abandon(try Spending.shared.beginVoice(model: "voice:bland:x", characters: 1)); XCTFail("a paid voice was let through") }
        catch { XCTAssertEqual(error.localizedDescription, SpendRules.chargesSentence) }
    }

    func testWithOneKeyEveryQuestionGoesToTheServiceInSettings() {
        for words in ["What's the weather?", "Ask Gemini what a quark is", "What does Gemini think of tea?"] {
            XCTAssertEqual(plan(words, priced: []), .go([Stop(service: .gemini, models: models)]), words)
        }
        XCTAssertEqual(plan("Think hard about chess", priced: []), .go([Stop(service: .gemini, models: models, kind: .hard)]))
    }

    func testAnotherServiceNeedsAKeyAndAPrice() {
        XCTAssertEqual(plan("Hello"), .go([Stop(service: .gemini, models: models)]), "Claude costs more, so it doesn't step in")
        XCTAssertEqual(plan("Ask Claude about tea", claudeOn: false),
                       .go([Stop(service: .anthropic, models: ["claude-haiku-5-5"], kind: .named), Stop(service: .gemini, models: models, kind: .fallback)]), "named by the owner")
        XCTAssertTrue(said(plan("Ask Claude about tea", priced: []))?.contains("key and its price") == true)
        XCTAssertTrue(said(plan("Second opinion", priced: []))?.contains("no other AI service") == true)
    }

    func testOnlyClearWordsMakeAQuestionHard() {
        for words in ["Think hard: which is safer?", "Alfred, give me the pros and cons", "Analyse this plan", "analyze it", "Explain it in-depth", "Think it through"] {
            XCTAssertEqual(ModelChoice.want(words, names: ["alfred"]), .hard, words)
        }
        for words in ["Compare these two", "Explain it step by step"] {
            XCTAssertEqual(ModelChoice.want(words, names: ["alfred"]), .careful, words)
        }
        for words in ["I think it's hard", "Give me my morning briefing: greet me, today's date", String(repeating: "word ", count: 200)] {
            XCTAssertEqual(ModelChoice.want(words, names: ["alfred"]), .everyday, words)
        }
    }

    func testAHardQuestionGoesToClaudeOnlyWithThePriceOfThatModel() {
        XCTAssertEqual(plan("Think hard about it"), .go([Stop(service: .anthropic, models: ["claude-sonnet-5-6"], kind: .hard), Stop(service: .gemini, models: models, kind: .fallback)]))
        XCTAssertEqual(plan("Think hard about it", priced: ["claude-haiku-5-5"]), .go([Stop(service: .gemini, models: models, kind: .hard)]))
        XCTAssertEqual(plan("Think hard about it", claudeOn: false), .go([Stop(service: .gemini, models: models, kind: .hard)]), "a key and a price are not enough")
        XCTAssertEqual(plan("Think hard about it", home: .anthropic, priced: ["claude-sonnet-5-6"]),
                       .go([Stop(service: .anthropic, models: ["claude-sonnet-5-6"], kind: .hard), Stop(service: .gemini, models: [models[0]], kind: .fallback)]), "the everyday model has no price here")
    }

    func testTheOwnerCanNameAServiceAtTheStart() {
        for words in ["Ask Claude who wrote Emma", "Alfred, ask Claude who wrote Emma", "ask cloud who wrote Emma", "Hey Alfred, please ask Claude"] {
            XCTAssertEqual(ModelChoice.want(words, names: ["alfred"]), .named(.anthropic), words)
        }
        XCTAssertEqual(ModelChoice.want("Ask Chat GPT", names: []), .named(.openai))
        XCTAssertEqual(ModelChoice.want("What does Gemini think?", names: []), .opinion(.gemini))
        XCTAssertEqual(ModelChoice.want("What\u{2019}s Claude\u{2019}s opinion on that", names: []), .opinion(.anthropic))
        XCTAssertEqual(ModelChoice.want("Get a second opinion from Claude", names: []), .second(.anthropic))
        XCTAssertEqual(ModelChoice.want("Give me a second opinion on that", names: []), .second(nil))
        for words in ["Text Claude and ask him to dinner", "Remind me to ask Claude", "Remind me to get a second opinion", "Get a second opinion from my doctor", "What does the cloud look like?", "Never ask Claude"] {
            XCTAssertEqual(ModelChoice.want(words, names: ["alfred"]), .everyday, words)
        }
    }

    func testWhenOffOnlyTheServiceInSettingsIsUsed() {
        XCTAssertEqual(plan("Think hard about it", others: false), .go([Stop(service: .gemini, models: models, kind: .hard)]))
        XCTAssertTrue(said(plan("Ask Claude about it", others: false))?.contains("only Gemini") == true)
    }

    func testASecondOpinionComesFromAServiceThatDidNotAnswer() {
        XCTAssertEqual(plan("Second opinion", last: (.gemini, false)), .go([Stop(service: .anthropic, models: ["claude-haiku-5-5"], kind: .opinion)]))
        XCTAssertEqual(plan("Second opinion", last: (.anthropic, false)), .go([Stop(service: .gemini, models: models, kind: .opinion)]))
        XCTAssertEqual(plan("What does Gemini think?", last: (.anthropic, false)), .go([Stop(service: .gemini, models: models, kind: .opinion)]))
    }

    func testAPrivateAnswerGetsNoSecondOpinion() {
        XCTAssertTrue(said(plan("Get a second opinion", last: (.gemini, true)))?.contains("private") == true)
        XCTAssertTrue(said(plan("Get a second opinion from Claude", last: (.gemini, true)))?.contains("private") == true)
        // A new question by name still goes; the private exchange is held back (mayGo).
        XCTAssertEqual(plan("What does Claude think of olives?", last: (.gemini, true)), .go([Stop(service: .anthropic, models: ["claude-haiku-5-5"], kind: .opinion)]))
    }

    func testOpenRouterAndACustomServerNeverJoinByThemselves() {
        XCTAssertEqual(plan("Hello", priced: ["openrouter/auto"]), .go([Stop(service: .gemini, models: models)]))
    }

    func testAPrivateExchangeStaysWithTheServiceThatAnsweredIt() {
        for kind in [ModelChoice.Kind.everyday, .hard, .named, .opinion, .fallback, .local] {
            XCTAssertEqual(ModelChoice.mayGo(own: true, isPrivate: true, isLast: false, to: kind), kind != .local)
            XCTAssertFalse(ModelChoice.mayGo(own: false, isPrivate: true, isLast: true, to: kind))
        }
        XCTAssertTrue(ModelChoice.mayGo(own: false, isPrivate: false, isLast: false, to: .named))
        XCTAssertTrue(ModelChoice.mayGo(own: false, isPrivate: false, isLast: true, to: .opinion))
        XCTAssertFalse(ModelChoice.mayGo(own: false, isPrivate: false, isLast: false, to: .opinion))
        XCTAssertFalse(ModelChoice.mayGo(own: false, isPrivate: false, isLast: true, to: .fallback))
    }

    func testAnAnswerAfterAPrivateOneStaysPrivateUnlessItOnlySearchedTheWeb() {
        XCTAssertTrue(ModelChoice.isPrivate(saw: true, sentPrivate: false, tools: ["web_search"]))
        XCTAssertTrue(ModelChoice.isPrivate(saw: false, sentPrivate: true, tools: []))
        XCTAssertTrue(ModelChoice.isPrivate(saw: false, sentPrivate: true, tools: ["create_event", "web_search"]))
        XCTAssertFalse(ModelChoice.isPrivate(saw: false, sentPrivate: true, tools: ["web_search"]))
        XCTAssertFalse(ModelChoice.isPrivate(saw: false, sentPrivate: false, tools: []))
    }

    func testAlfredSaysWhoAnsweredAndWhy() {
        let claude = Stop(service: .anthropic, models: ["m"], kind: .fallback)
        XCTAssertEqual(ModelChoice.notice(claude, home: .gemini, failed: [(service: .gemini, why: "is at its usage limit")], memories: true),
                       "Gemini is at its usage limit, so Claude answered, without your memories.")
        XCTAssertNil(ModelChoice.notice(Stop(service: .gemini, models: []), home: .gemini, failed: [], memories: true))
        XCTAssertEqual(ModelChoice.notice(Stop(service: .anthropic, models: [], kind: .hard), home: .gemini, failed: [], memories: true), "I put this one to Claude.")
    }

    func testSpendingAsksForEveryPriceTheRuleNeeds() {
        func names(_ home: Provider, _ keys: Set<Provider>) -> [String] {
            ModelChoice.priced(home: home, homeModels: home.models, keys: keys).map { Spending.modelKey($0.0, $0.1) }
        }
        XCTAssertEqual(names(.gemini, [.gemini]), Provider.gemini.models.map { "gemini:" + $0 })
        XCTAssertEqual(names(.gemini, [.gemini, .anthropic, .openai]),
                       Provider.gemini.models.map { "gemini:" + $0 } + ["anthropic:claude-haiku-5-5", "openai:gpt-5.4-mini", "anthropic:claude-sonnet-5-6"])
        XCTAssertEqual(names(.anthropic, [.anthropic]), ["anthropic:claude-haiku-5-5", "anthropic:claude-sonnet-5-6"])
    }

    func testTheModelsToPickFrom() {
        for p in Provider.allCases {
            XCTAssertEqual(Set(p.choices).count, p.choices.count, p.label)
            XCTAssertEqual(Array(p.choices.prefix(p.models.count)), p.models, p.label)
        }
        XCTAssertTrue(Set(Provider.anthropic.choices).isSuperset(of: ["claude-haiku-5-5", "claude-sonnet-5-6", "claude-opus-5-6", "claude-fable-5-2"]))
        // A model without a free tier is offered but never tried by itself.
        XCTAssertFalse(Provider.gemini.models.contains { $0.contains("pro") })
        XCTAssertFalse(Provider.anthropic.models.contains("claude-opus-5-6"))
    }
}
