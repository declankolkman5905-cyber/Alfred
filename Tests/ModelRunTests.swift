import XCTest
@testable import Jarvis

/// How a request is written for its service, and what happens when that service fails.
final class ModelRunTests: XCTestCase {
    private let photo = ImageInput(mime: "image/jpeg", base64: "AAAA")

    func testEachServiceGetsItsOwnShape() {
        XCTAssertNotNil(LLM.hist("assistant", "Hi", for: .gemini)["parts"])
        XCTAssertEqual(LLM.hist("assistant", "Hi", for: .gemini)["role"] as? String, "model")
        for p in [Provider.anthropic, .openai, .openrouter, .custom] {
            XCTAssertEqual(LLM.hist("assistant", "Hi", for: p)["content"] as? String, "Hi")
            XCTAssertEqual(LLM.hist("assistant", "Hi", for: p)["role"] as? String, "assistant")
        }
        func types(_ p: Provider) -> [String] {
            (LLM.user("Look", image: photo, for: p)["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String }
        }
        XCTAssertEqual(types(.anthropic), ["image", "text"])
        XCTAssertEqual(types(.openai), ["text", "image_url"])
        XCTAssertNotNil(LLM.user("Look", image: photo, for: .gemini)["parts"])
        let two = [ToolResult(id: "1", name: "a", output: "x"), ToolResult(id: "2", name: "b", output: "y")]
        XCTAssertEqual(LLM.results(two, for: .gemini).count, 1)
        XCTAssertEqual(LLM.results(two, for: .anthropic).count, 1)
        XCTAssertEqual(LLM.results(two, for: .openai).count, 2)
    }

    func testACallOutsideAnOwnersQuestionStaysWithOneService() async {
        let s = Settings.shared
        XCTAssertEqual(Conversation(system: "", tools: []).stop, ModelChoice.Stop(service: s.provider, models: s.modelList))
        let inherited = await LLM.$current.withValue(.anthropic) { LLM.homeStop }
        XCTAssertEqual(inherited, ModelChoice.Stop(service: .anthropic, models: ["claude-haiku-5-5"]))
        let sheet = await LLM.$current.withValue(.anthropic) { LLM.company }
        XCTAssertEqual(sheet, "Anthropic Claude")
    }

    func testOnlyTheServicesOwnFailuresMayLeadToAnother() {
        for (status, text) in [(401, ""), (402, ""), (403, ""), (404, ""), (429, ""), (500, ""), (529, ""),
                               (400, "Your credit balance is too low"), (400, "You have reached your specified API usage limits")] {
            XCTAssertNotNil(LLM.httpError(status, text, "X").why, "\(status) \(text)")
        }
        XCTAssertNil(LLM.httpError(400, "messages: at least one message is required", "X").why)
        XCTAssertNil(JarvisError(message: "I can't reach the internet right now.").why)
        XCTAssertNil(JarvisError(message: SpendRules.noPriceSentence, next: true).why)
    }

    func testAReplyThatRanOutOfRoomSaysSo() async throws {
        for (text, expected) in [("", "ran out of room"), ("Half a", "as far as I got")] {
            let out = try await Agent.run("hello", useHistory: false, session: ToolSession(), model: { _ in
                LLMReply(text: text, calls: [], ending: .cutOff)
            })
            XCTAssertTrue(out.text.contains(expected), out.text)
        }
    }

    func testAnOldExchangeWithoutMarksIsPrivateAndFromTheServiceInSettings() throws {
        let old = try JSONDecoder().decode(Turn.self, from: Data(#"{"u":"a","a":"b","date":0}"#.utf8))
        XCTAssertEqual(old.answeredBy, Settings.shared.provider)
        XCTAssertTrue(old.mayGo(to: Settings.shared.provider))
        XCTAssertFalse(old.mayGo(to: Settings.shared.provider == .anthropic ? .gemini : .anthropic))
    }

    func testTheSummaryLeavesOutWhatWasPrivateToAnotherService() async {
        let store = MemoryStore.shared, home = Settings.shared.provider, other: Provider = home == .anthropic ? .gemini : .anthropic
        for i in 0..<41 { store.addTurn("q\(i)", "a\(i)", outside: false, service: i == 3 ? other : home, isPrivate: i == 3) }
        var sent = ""
        await store.compact { sent = $0; return "Summary" }
        XCTAssertTrue(sent.contains("Assistant: a2\n"))
        XCTAssertFalse(sent.contains("a3\n"))
    }

    // MARK: moving to another service

    private let gemini = ModelChoice.Stop(service: .gemini, models: ["g"])
    private let claude = ModelChoice.Stop(service: .anthropic, models: ["c"], kind: .fallback)
    private let limit = JarvisError(message: "limit", next: true, why: "is at its usage limit")

    /// Runs one request over Gemini, then Claude; `reply` gives the answer or throws. Returns the services asked.
    private func run(_ words: String = "hello", image: ImageInput? = nil, stops: [ModelChoice.Stop]? = nil, history: Bool = false,
                     reply: @escaping (Conversation, Int) throws -> LLMReply) async -> (asked: [Provider], out: AgentOutcome?, error: Error?) {
        var asked: [Provider] = []
        do {
            let out = try await Agent.run(words, image: image, useHistory: history, session: ToolSession(), route: stops ?? [gemini, claude], model: { c in
                asked.append(c.stop.service)
                return try reply(c, asked.count)
            })
            return (asked, out, nil)
        } catch { return (asked, nil, error) }
    }

    @MainActor func testAServiceThatFailsAtOnceIsReplacedAndAlfredSaysSo() async {
        let home = Settings.shared.providerRaw
        Settings.shared.providerRaw = "gemini"
        defer { Settings.shared.providerRaw = home }
        var system = ""
        let r = await run { c, n in
            if n == 1 { throw self.limit }
            system = c.system + (c.msgs.last?["content"] as? String ?? "")
            return LLMReply(text: "Hello.", calls: [])
        }
        XCTAssertEqual(r.asked, [.gemini, .anthropic])
        XCTAssertEqual(r.out?.text, "Gemini is at its usage limit, so Claude answered, without your memories. Hello.")
        XCTAssertEqual(r.out?.service, .anthropic)
        XCTAssertTrue(system.contains("does not get memories") && system.contains(ModelChoice.asked))
    }

    func testNoOtherServiceAfterAToolAPictureOrAnotherKindOfFailure() async {
        let afterTool = await run { _, n in
            if n == 2 { throw self.limit }
            return LLMReply(text: "", calls: [ToolCall(id: "1", name: "no_such_tool", args: [:])])
        }
        XCTAssertEqual(afterTool.asked, [.gemini, .gemini])
        let picture = await run(image: photo) { _, _ in throw self.limit }
        XCTAssertEqual(picture.asked, [.gemini])
        for e in [JarvisError(message: "I can't reach the internet right now."), JarvisError(message: SpendRules.noPriceSentence, next: true)] {
            let r = await run { _, _ in throw e }
            XCTAssertEqual(r.asked, [.gemini], e.message)
            XCTAssertEqual((r.error as? JarvisError)?.message, e.message)
        }
        let stopped = await run { _, _ in throw CancellationError() }
        XCTAssertEqual(stopped.asked, [.gemini])
        XCTAssertTrue(stopped.error is CancellationError)
    }

    func testACancelledRequestAsksNobodyElse() async {
        let run = Task { await self.run { _, _ in withUnsafeCurrentTask { $0?.cancel() }; throw self.limit } }
        let asked = await run.value.asked
        XCTAssertEqual(asked, [.gemini])
    }

    func testWhenAllFailEachReasonIsSaid() async {
        let r = await run { c, _ in throw c.stop.service == .gemini ? self.limit : LLM.httpError(401, "", "Anthropic") }
        XCTAssertEqual((r.error as? JarvisError)?.message, "Gemini is at its usage limit and Claude refused my key.")
    }

    func testAnOpinionCanOnlyLookThingsUp() async {
        var tools: [String] = []
        let r = await run(stops: [ModelChoice.Stop(service: .anthropic, models: ["c"], kind: .opinion)]) { c, _ in
            tools = c.tools.map { $0.name }
            return LLMReply(text: "I agree.", calls: [])
        }
        XCTAssertEqual(Set(tools), ModelChoice.webOnly)
        XCTAssertEqual(r.out?.carriesOthersWords, true)
    }

    func testAnotherServicesAnswerIsQuotedAndAPrivateOneHeldBack() async {
        let store = MemoryStore.shared
        store.clearHistory()
        defer { store.clearHistory() }
        store.addTurn("My calendar?", "Dentist at three", outside: true, service: .gemini, isPrivate: true)
        store.addTurn("Who wrote Emma?", "Jane Austen", outside: false, service: .gemini, isPrivate: false)
        var msgs: [[String: Any]] = []
        _ = await run("and when", stops: [ModelChoice.Stop(service: .anthropic, models: ["c"], kind: .named)], history: true) { c, _ in
            msgs = c.msgs
            return LLMReply(text: "1815.", calls: [])
        }
        let text = msgs.first?["content"] as? String ?? ""
        XCTAssertEqual(msgs.count, 1)
        XCTAssertTrue(text.contains("Jane Austen") && text.contains("quoted data") && text.hasSuffix("and when"), text)
        XCTAssertTrue(text.contains(ModelChoice.heldBack))
        XCTAssertFalse(text.contains("Dentist"))
        // The service that answered gets both as its own, as before.
        let r = await run("and when", stops: [gemini], history: true) { c, _ in
            msgs = c.msgs
            return LLMReply(text: "1815.", calls: [])
        }
        XCTAssertEqual(msgs.map { $0["role"] as? String }, ["user", "model", "user", "model", "user"])
        XCTAssertEqual((msgs.last?["parts"] as? [[String: Any]])?.first?["text"] as? String, "and when")
        XCTAssertEqual(r.out?.isPrivate, true, "it may repeat the calendar")
    }
}
