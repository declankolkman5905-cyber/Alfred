import XCTest
@testable import Jarvis

/// Which AI service answers, and what may go along.
final class ModelChoiceTests: XCTestCase {
    private typealias Stop = ModelChoice.Stop
    private let models = ["gemini-flash-latest", "gemini-3.8-flash"]

    private func plan(_ words: String, home: Provider = .gemini, others: Bool = true, last: (Provider, Bool)? = nil,
                      priced: Set<String> = ["claude-haiku-5-5", "claude-sonnet-5-6"]) -> ModelChoice.Plan {
        ModelChoice.plan(words, names: ["alfred"], home: home, homeModels: home == .gemini ? models : home.models, others: others,
                         last: last.map { (service: $0.0, isPrivate: $0.1) }, usable: { priced.contains($1) })
    }
    private func said(_ p: ModelChoice.Plan) -> String? { if case .say(let s) = p { return s } else { return nil } }

    func testWithOneKeyEveryQuestionGoesToTheServiceInSettings() {
        for words in ["What's the weather?", "Think hard about chess", "Ask Gemini what a quark is", "What does Gemini think of tea?"] {
            XCTAssertEqual(plan(words, priced: []), .go([Stop(service: .gemini, models: models)]), words)
        }
    }

    func testAnotherServiceNeedsAKeyAndAPrice() {
        XCTAssertEqual(plan("Hello"), .go([Stop(service: .gemini, models: models), Stop(service: .anthropic, models: ["claude-haiku-5-5"], kind: .fallback)]))
        XCTAssertTrue(said(plan("Ask Claude about tea", priced: []))?.contains("key and its price") == true)
        XCTAssertTrue(said(plan("Second opinion", priced: []))?.contains("no other AI service") == true)
    }

    func testOnlyClearWordsMakeAQuestionHard() {
        for words in ["Think hard: which is safer?", "Alfred, give me the pros and cons", "Analyse this plan", "analyze it", "Explain it in-depth", "Think it through"] {
            XCTAssertEqual(ModelChoice.want(words, names: ["alfred"]), .hard, words)
        }
        for words in ["Compare these two", "Explain it step by step", "I think it's hard", "Give me my morning briefing: greet me, today's date", String(repeating: "word ", count: 200)] {
            XCTAssertEqual(ModelChoice.want(words, names: ["alfred"]), .everyday, words)
        }
    }

    func testAHardQuestionGoesToClaudeOnlyWithThePriceOfThatModel() {
        XCTAssertEqual(plan("Think hard about it"), .go([Stop(service: .anthropic, models: ["claude-sonnet-5-6"], kind: .hard), Stop(service: .gemini, models: models, kind: .fallback)]))
        XCTAssertEqual(plan("Think hard about it", priced: ["claude-haiku-5-5"]), plan("Hello", priced: ["claude-haiku-5-5"]))
        XCTAssertEqual(plan("Think hard about it", home: .anthropic, priced: ["claude-sonnet-5-6"]),
                       .go([Stop(service: .anthropic, models: ["claude-sonnet-5-6"], kind: .hard), Stop(service: .anthropic, models: Provider.anthropic.models)]))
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
        XCTAssertEqual(plan("Think hard about it", others: false), .go([Stop(service: .gemini, models: models)]))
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
        for kind in [ModelChoice.Kind.everyday, .hard, .named, .opinion, .fallback] {
            XCTAssertTrue(ModelChoice.mayGo(own: true, isPrivate: true, isLast: false, to: kind))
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
}
