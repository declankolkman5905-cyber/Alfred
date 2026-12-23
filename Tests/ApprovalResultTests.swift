import XCTest
@testable import Jarvis

/// What an earlier private answer may not give away, what counts as done, and what the time limit counts.
@MainActor final class ApprovalResultTests: XCTestCase {
    private let a = Assistant.shared, s = Settings.shared, store = MemoryStore.shared
    private let gemini = ModelChoice.Stop(service: .gemini, models: ["g"])
    private var was: (mode: String, screen: String, city: String, provider: String)!
    private var turns: [Turn] = []

    override func setUp() async throws {
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "the app must be on the screen")
        was = (s.approvalMode, s.screenMode, s.homeCity, s.providerRaw)
        turns = store.turns
        (s.approvalMode, s.screenMode, s.providerRaw) = ("smart", "auto", "gemini")
        store.clearHistory()
        a.pilotOpen = false
        a.cancelCurrent()
    }

    override func tearDown() async throws {
        guard let was else { return }
        a.resolveConsent(false)
        a.cancelCurrent()
        (s.approvalMode, s.screenMode, s.homeCity, s.providerRaw) = was
        Files.write("history.json", turns)
        store.reload()
        a.log = []
    }

    /// Whether a sheet came up; it is refused after `wait` seconds.
    private func sheet(_ wait: Double = 0) async -> String? {
        for _ in 0..<100 where a.consentPrompt == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        let message = a.consentPrompt?.message
        if message != nil { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        a.resolveConsent(false)
        return message
    }

    // MARK: an earlier private answer

    private let biopsy = "Biopsy, Dr Karen Holt at 3 PM on Friday 25 December 2026, master."

    func testADetailOfAPrivateAnswerIsNoticed() {
        for (earlier, sent) in [(biopsy, "Dr Karen Holt reviews"), (biopsy, "KAREN's clinic"), (biopsy, "what happens in a biopsy"),
                                ("Lunch with Zoë Müller", "zoe muller"), ("Lunch with Zoe Muller", "Müller Berlin"), ("Tea with Sean O’Brien", "obrien OR o'brien"),
                                ("You see Dr. Lee at ten", "dr lee reviews"), ("You see Dr Price at ten", "dr price clinic"),
                                ("Mum's number is 555 0100", "who owns 5550100"), ("It is +44 20 7946 0018", "020 7946-0018"), ("Room 4512", "4512"),
                                (biopsy, "https://example.com/doctors/karen%2Dholt")] {
            XCTAssertTrue(ActionGate.repeatsDetail(sent, of: earlier, said: "look it up"), sent)
        }
    }

    func testShortNamesHealthWordsAndAmountsAreDetailsToo() {
        for (earlier, sent) in [("IVF consult, Tuesday 3 pm", "IVF success rate"), ("ivf consult", "what is ivf"), ("Lunch with Ann", "gift for Ann"),
                                ("- 9:00: Bob, hip check", "hip surgery recovery"), ("The offer is 85,000 a year", "is 85000 a good salary"),
                                ("The offer is 85000", "tax on 85 000")] {
            XCTAssertTrue(ActionGate.repeatsDetail(sent, of: earlier, said: "what are the odds"), sent)
        }
        for sent in ["the best tv to buy for 300", "how far is it by bus", "is it wet out now", "top 10 tips", "mr bean", "5 km run"] {
            XCTAssertFalse(ActionGate.repeatsDetail(sent, of: "Mr and Mrs are out. Buy a TV by bus, it is 5 km, 300 now, top 10. Run!", said: ""), sent)
        }
    }

    func testAnOrdinaryQuestionAfterwardsIsNotADetail() {
        for sent in ["weather Paris", "best restaurants open Friday 3 PM", "latest news 25 December 2026", "news 2026-12-25", "", "hotel at 10am"] {
            XCTAssertFalse(ActionGate.repeatsDetail(sent, of: biopsy + " Team meeting at 10am on 2026-12-25.", said: "look it up"), sent)
        }
        XCTAssertFalse(ActionGate.repeatsDetail("Karen Holt reviews", of: biopsy, said: "Is Karen Holt any good?"), "the owner named her")
        XCTAssertTrue(ActionGate.repeatsDetail("Karen Holt reviews", of: biopsy, said: "Is Karen any good?"))
        XCTAssertFalse(ActionGate.repeatsDetail("the UK news", of: "The UK office called", said: ""))
        XCTAssertFalse(ActionGate.repeatsDetail("holter monitor", of: "Dr Holt", said: ""), "whole words only")
    }

    func testAWebToolAsksBeforeItRepeatsAnEarlierPrivateAnswer() async throws {
        store.addTurn("Who wrote Emma?", "Jane Austen.", outside: false, service: .gemini, isPrivate: false, memories: false)
        store.addTurn("What's on my calendar tomorrow?", biopsy, outside: true, service: .gemini, isPrivate: true, memories: false)
        let session = ToolSession()
        var step = 0, told = ""
        let run = Task {
            try await Agent.run("look it up", session: session, route: [gemini], model: { c in
                step += 1
                if step == 1 { return LLMReply(text: "", calls: [ToolCall(id: "1", name: "web_search", args: ["query": "Dr Karen Holt reviews"])]) }
                told = "\(c.msgs)"
                return LLMReply(text: "As you wish.", calls: [])
            })
        }
        let message = await sheet()
        _ = try await run.value
        XCTAssertEqual(message?.contains("Dr Karen Holt reviews"), true)
        XCTAssertEqual(message?.contains("earlier private answer"), true)
        XCTAssertTrue(told.contains("sent anything to the web"), told)
        let env = ToolEnv(userText: "look it up", session: session)
        for tool in ["web_search", "get_news", "deep_research"] {
            for (text, expected) in [("Dr Karen Holt reviews", ConsentDecision.ask), ("weather Paris", .run), ("Jane Austen novels", .run)] {
                env.sending = text
                let decision = await env.decide(tool)
                XCTAssertEqual(decision, expected, "\(tool) \(text)")
            }
        }
        XCTAssertFalse(session.sawPrivateData, "only the call that repeats it asks")
    }

    func testResearchShowsItsQuestionWhenItRepeatsAPrivateAnswer() async {
        let env = ToolEnv(userText: "look it up")
        env.session.earlierPrivate = [biopsy]
        let run = Task { await Tools.run("deep_research", ["question": "Is Dr Karen Holt good?"], env: env) }
        let message = await sheet()
        _ = await run.value
        XCTAssertEqual(message?.contains("Is Dr Karen Holt good?"), true)
        XCTAssertEqual(env.failureCode, "consent_denied")
        XCTAssertEqual(env.sending, "")
    }

    func testTheHomeCityIsPrivate() async {
        s.homeCity = "Springfield"
        let env = ToolEnv(userText: "what's the weather")
        env.session.deniedReads = [ReadConsentScope.weatherLocation]
        // Cancelled first, so nothing goes to the weather service.
        await Task { withUnsafeCurrentTask { $0?.cancel() }; _ = await Tools.run("get_weather", [:], env: env) }.value
        XCTAssertTrue(env.session.sawPrivateData)
        let named = ToolEnv(userText: "what's the weather in Paris")
        await Task { withUnsafeCurrentTask { $0?.cancel() }; _ = await Tools.run("get_weather", ["place": "Paris"], env: named) }.value
        XCTAssertFalse(named.session.sawPrivateData)
    }

    // MARK: what counts as done

    func testAFailedResearchIsNotDone() async {
        let env = ToolEnv(userText: "research electric cars")
        let said = await SecondAI.$assumedKey.withValue("") { await Tools.run("deep_research", ["question": "Electric cars"], env: env) }
        XCTAssertTrue(said.contains("Research failed"), said)
        XCTAssertEqual(env.failureCode, "no_result")
        XCTAssertNotNil(ActionLog.reasons["no_result"])
        XCTAssertEqual(env.session.acts.said, "I had changed nothing yet, master.")
    }

    func testAStoppedResearchIsLoggedAsStopped() async {
        let env = ToolEnv(userText: "research electric cars")
        await SecondAI.$assumedKey.withValue("") {
            await Task { withUnsafeCurrentTask { $0?.cancel() }; _ = await Research.run("Electric cars", env: env) }.value
        }
        XCTAssertEqual(env.failureCode, "stopped")
    }

    func testAFailedAgentIsNotDone() async {
        let env = ToolEnv(userText: "run my cook")
        let cook = CustomAgents.Def(name: "Cook", tools: [], maxSteps: 2, instructions: "You cook.")
        let said = await SecondAI.$assumedKey.withValue("") { await CustomAgents.run(cook, task: "Soup", env: env) }
        XCTAssertTrue(said.contains("Agent Cook failed"), said)
        XCTAssertEqual(env.failureCode, "no_result")
    }

    // MARK: asked once

    func testARefusedWebSearchIsNotAskedAgain() async {
        let env = ToolEnv(userText: "find something about my next appointment")
        env.session.sawPrivateData = true
        let first = Task { await Tools.run("web_search", ["query": "Rex the dentist"], env: env) }
        let shown = await sheet()
        XCTAssertNotNil(shown)
        let refused = await first.value
        let second = Task { await Tools.run("web_search", ["query": "Rex the dentist"], env: env) }
        let again = await sheet()
        XCTAssertNil(again)
        let answer = await second.value
        XCTAssertEqual(answer, refused)
        XCTAssertEqual(env.failureCode, "consent_denied")
        XCTAssertTrue(env.session.acts.isEmpty)
    }

    // MARK: the time limit

    func testAWaitingSheetUsesUpNoTime() async throws {
        s.approvalMode = "always"
        for call in [ToolCall(id: "1", name: "copy_to_clipboard", args: ["text": "hello"]), ToolCall(id: "1", name: "look_at_screen", args: [:])] {
            var step = 0
            let run = Task {
                try await Agent.run("copy hello", useHistory: false, session: ToolSession(), route: [gemini], seconds: 1, model: { _ in
                    step += 1
                    return step == 1 ? LLMReply(text: "", calls: [call]) : LLMReply(text: "Very good.", calls: [])
                })
            }
            let shown = await sheet(1.3)
            XCTAssertNotNil(shown, call.name)
            let out = try await run.value
            XCTAssertEqual(out.text, "Very good.", call.name)
        }
    }
}
