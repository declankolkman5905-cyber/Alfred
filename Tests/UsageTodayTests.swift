import XCTest
@testable import Jarvis
import UltronKit

/// Today's counter, and leaving a used-up model alone.
final class UsageTodayTests: XCTestCase {
    private let pacific = TimeZone(identifier: "America/Los_Angeles")!
    private var folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("usage-" + UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("usage.json") }
    private func store() -> UsageToday { UsageToday(file: file, local: TimeZone(identifier: "Europe/London")!) }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func at(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
    private var noon: Date { at("2026-12-22T20:00:00Z") }

    private func limit(_ quota: String, retry: String = "34s") -> Data {
        Data(#"{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.QuotaFailure","violations":[{"quotaId":"\#(quota)"}]},{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"\#(retry)"}]}}"#.utf8)
    }
    private var daily: Data { limit("GenerateRequestsPerDayPerProjectPerModel-FreeTier") }
    private var minute: Data { limit("GenerateRequestsPerMinutePerProjectPerModel-FreeTier") }

    private func ask(_ u: UsageToday, _ model: String, _ status: Int, _ body: Data = Data(), at date: Date, service: Provider = .gemini) async {
        _ = try? await u.counted(service, model, now: { date }) { (status, body) }
    }

    func testGeminisDayEndsAtPacificMidnightInWinterAndSummer() async {
        let u = store()
        XCTAssertEqual(u.dayEnd(.gemini, after: at("2026-12-22T20:00:00Z")), at("2026-12-23T08:00:00Z"))
        XCTAssertEqual(u.dayEnd(.gemini, after: at("2026-07-01T20:00:00Z")), at("2026-07-02T07:00:00Z"))
        XCTAssertEqual(u.dayEnd(.anthropic, after: at("2026-12-22T20:00:00Z")), at("2026-12-23T00:00:00Z"))
        for (before, after) in [("2026-12-23T07:59:00Z", "2026-12-23T08:01:00Z"), ("2026-07-02T06:59:00Z", "2026-07-02T07:01:00Z")] {
            await ask(u, "g", 200, at: at(before))
            XCTAssertEqual(u.today(now: at(before))?.first?.tally.sent, 1)
            XCTAssertEqual(u.today(now: at(after)), [])
        }
    }

    func testBothKindsOfLimitAreToldApartAndUnknownCountsAsShort() {
        XCTAssertEqual(UsageToday.failure(429, daily), .limit(daily: true, retry: 34))
        XCTAssertEqual(UsageToday.failure(429, minute), .limit(daily: false, retry: 34))
        XCTAssertEqual(UsageToday.failure(429, Data("Too many".utf8)), .limit(daily: false, retry: nil))
        XCTAssertEqual(UsageToday.failure(429, limit("SomethingNew")), .limit(daily: false, retry: 34))
        XCTAssertEqual(UsageToday.failure(401, Data()), .refused)
        XCTAssertEqual(UsageToday.failure(503, Data()), .busy)
        XCTAssertEqual(UsageToday.failure(404, Data()), .other)
    }

    func testAUsedUpModelIsSkippedAndComesBack() async {
        let u = store(), models = ["a", "b"]
        await ask(u, "a", 429, daily, at: noon)
        XCTAssertEqual(u.queue(.gemini, models, now: noon), [1])
        XCTAssertEqual(u.queue(.gemini, models, now: at("2026-12-23T07:59:00Z")), [1])
        XCTAssertEqual(u.queue(.gemini, models, now: at("2026-12-23T08:00:00Z")), [0, 1])
        await ask(u, "b", 429, limit("PerMinute", retry: "90000s"), at: noon)
        XCTAssertEqual(u.queue(.gemini, models, now: noon.addingTimeInterval(3599)), [1])   // both rest: the sooner one
        XCTAssertEqual(u.queue(.gemini, models, now: noon.addingTimeInterval(3600)), [1])
        XCTAssertEqual(store().queue(.gemini, ["a", "c"], now: noon), [1], "kept over a restart")
    }

    func testTwoOtherFailuresInARowRestAModelButNoInternetOrABadKeyDoNot() async {
        let u = store(), models = ["a", "b"]
        await ask(u, "a", 500, at: noon)
        XCTAssertEqual(u.queue(.gemini, models, now: noon), [0, 1])
        await ask(u, "a", 200, at: noon)
        await ask(u, "a", 500, at: noon)
        XCTAssertEqual(u.queue(.gemini, models, now: noon), [0, 1], "not in a row")
        await ask(u, "a", 500, at: noon)
        XCTAssertEqual(u.queue(.gemini, models, now: noon.addingTimeInterval(119)), [1])
        XCTAssertEqual(u.queue(.gemini, models, now: noon.addingTimeInterval(120)), [0, 1])
        for _ in 0..<3 {
            await ask(u, "b", 401, at: noon)
            _ = try? await u.counted(.gemini, "b", now: { self.noon }) { throw JarvisError(message: "I can't reach the internet right now.") }
        }
        XCTAssertEqual(u.queue(.gemini, ["b"], now: noon), [0])
        XCTAssertEqual(u.queue(.gemini, ["b", "c"], now: noon), [0, 1])
    }

    func testTheChosenModelIsStillAskedAndWhenAllRestOnlyTheSoonest() async {
        let u = store(), models = ["a", "b", "c"]
        await ask(u, "a", 429, daily, at: noon)
        XCTAssertEqual(u.queue(.gemini, models, chosen: "a", now: noon), [0, 1, 2])
        await ask(u, "b", 429, minute, at: noon)
        await ask(u, "c", 429, daily, at: noon)
        XCTAssertEqual(u.queue(.gemini, models, now: noon), [1])
        XCTAssertEqual(u.queue(.gemini, models, chosen: "c", now: noon), [2])
        let e = u.restated(JarvisError(message: "limit", next: true, why: "is at its usage limit"), .gemini, models, now: noon)
        XCTAssertEqual(e.message, "Gemini can't take my questions just now, master. It is likely to work again at 8:00 pm.")
        let other = JarvisError(message: "no price", next: true)
        XCTAssertEqual(u.restated(other, .gemini, ["z"], now: noon).message, "no price")
        XCTAssertEqual(u.restated(other, .gemini, ["a", "z"], now: noon).why, "is at its usage limit")
        u.forgetRests(.gemini, now: noon)
        XCTAssertEqual(u.queue(.gemini, models, now: noon), [0, 1, 2])
    }

    /// The real call, as far as the Mac can go: the spend meter is Rust, so the model left over is one it refuses first.
    /// Asked at all, "one" would end differently: it has no price.
    @MainActor func testTheCallPassesOverARestingModelAndSaysWhenItWillWorkAgain() async throws {
        try Spending.shared.setPrice("custom:two", ModelPrice(inputMicrosPerMillion: 1, outputMicrosPerMillion: 1))
        _ = try await UsageToday.shared.counted(.custom, "one") { (429, self.daily) }
        let s = Settings.shared, old = (s.providerRaw, s.model, s.baseURL)
        defer { (s.providerRaw, s.model, s.baseURL) = old }
        (s.providerRaw, s.model, s.baseURL) = ("custom", "", "http://localhost:1/v1")
        let c = Conversation(system: "", tools: [], stop: ModelChoice.Stop(service: .custom, models: ["one", "two"]))
        c.noTools = true
        c.msgs = [LLM.hist("user", "secretwords", for: .custom)]
        do { _ = try await LLM.call(c); XCTFail("something answered") } catch {
            let said = (error as? JarvisError)?.message ?? ""
            XCTAssertTrue(said.hasPrefix("Your own server can't take my questions just now, master. It is likely to work again at "), said)
        }
    }

    func testTheFileHoldsNoWords() async throws {
        let u = store()
        await ask(u, "a", 200, Data(#"{"text":"secretwords"}"#.utf8), at: noon)
        await ask(u, "a", 429, daily, at: noon)
        let saved = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(saved.contains("gemini:a"))
        XCTAssertFalse(saved.contains("secretwords") || saved.contains("RESOURCE_EXHAUSTED"))
    }

    /// Resting models add no service: with only free ones allowed the route stays as it was.
    func testSkippingAddsNoPaidStep() async {
        let u = store()
        func route() -> ModelChoice.Plan {
            var facts = WhoAnswers.Facts()
            (facts.home, facts.homeModels, facts.others, facts.freeOnly) = (.gemini, Provider.gemini.models, true, true)
            facts.keys = [.gemini]
            for m in Provider.gemini.models { facts.prices[Spending.modelKey(.gemini, m)] = ModelPrice(inputMicrosPerMillion: 0, outputMicrosPerMillion: 0) }
            return ModelChoice.plan("hello", names: [], facts: facts, last: nil)
        }
        let before = route()
        for m in Provider.gemini.models { await ask(u, m, 429, daily, at: noon) }
        XCTAssertEqual(route(), before)
        guard case .go(let stops) = before else { return XCTFail("no route") }
        XCTAssertEqual(stops.map(\.service), [.gemini])
        XCTAssertEqual(u.queue(.gemini, Provider.gemini.models, now: noon).count, 1)
    }

    func testRequestsAtTheSameTimeAreAllCounted() async {
        let u = store(), when = noon
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<60 { group.addTask { _ = try? await u.counted(.gemini, "a", now: { when }) { (i % 3 == 0 ? 500 : 200, Data()) } } }
        }
        let t = store().today(now: when)?.first?.tally
        XCTAssertEqual([t?.sent, t?.answered, t?.busy], [60, 40, 20])
    }

    func testNumbersTimesAndWhatIsSaid() async {
        let u = store()
        for (start, end) in [(0.0, 1.0), (0, 3.2)] {
            var times = [noon.addingTimeInterval(start), noon.addingTimeInterval(end)]
            _ = try? await u.counted(.gemini, "gemini-3.6-flash", now: { times.removeFirst() }) { (200, Data()) }
        }
        await ask(u, "gemini-3.6-flash", 429, daily, at: noon)
        let line = u.today(now: noon)!.first!
        XCTAssertEqual(u.words(line).title, "Gemini 3.6 Flash: 3 questions, 1 failed, 2.1 seconds on average")
        XCTAssertEqual(u.words(line).detail, "Limit reached at 2 today, back at 8:00 am. Slowest 3.2 seconds. Failures: 1 limit.")
        XCTAssertEqual(u.answer(to: "how many questions have i used today", now: noon),
                       "I have sent 3 questions today, master. Google doesn't publish what is left for this key. One model has reached its daily limit; it is back at 8:00 am.")
        XCTAssertTrue(u.answer(to: "how many questions are left", now: noon)!.hasPrefix("I can't tell, master. Google doesn't publish"))
        XCTAssertNotNil(u.answer(to: "how many questions do i have left today", now: noon))
        XCTAssertNil(u.answer(to: "how many questions are left in the exam", now: noon))
        XCTAssertNil(u.answer(to: "how many questions have i used to practise", now: noon))
        XCTAssertEqual(UsageToday.title("claude-haiku-5-5"), "Claude Haiku 5.5")
    }

    @MainActor func testAlfredAnswersTheQuestionWithoutAnyService() async {
        let said = await Assistant.shared.answer("Alfred, how many questions have I used today?", speak: false)
        XCTAssertTrue(said.hasPrefix("I have sent 0 questions today, master."), said)
    }

    func testABrokenFileStartsAtZeroAndAClockSetBackFreesTheModels() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        let u = store()
        XCTAssertEqual(u.today(now: noon), [])
        await ask(u, "a", 429, daily, at: noon)
        let earlier = noon.addingTimeInterval(-3 * 86400)
        XCTAssertEqual(u.queue(.gemini, ["a", "b"], now: earlier), [0, 1])
        await ask(u, "b", 200, at: earlier)
        XCTAssertEqual(u.today(now: noon)?.first?.tally.sent, 1, "the later day is still there")
        await ask(u, "b", 200, at: noon.addingTimeInterval(14 * 86400))
        XCTAssertEqual(u.today(now: noon), [], "fourteen days are kept")
    }

    func testNaturalWaysOfAsking() {
        let u = store()
        for q in ["how many questions have i asked you today", "how many questions did i ask you today", "how many more questions can i ask today",
                  "how many questions have i got left today", "how many questions have i used today"] {
            XCTAssertNotNil(u.answer(to: q, home: .gemini, now: noon), q)
        }
        XCTAssertTrue(u.answer(to: "how many more questions can i ask today", home: .gemini, now: noon)!.hasPrefix("I can't tell"))
    }

    func testSeveralUsedUpModelsAreCounted() async {
        let u = store()
        for m in ["a", "b", "c"] { await ask(u, m, 429, daily, at: noon) }
        let said = u.answer(to: "how many questions are left", home: .gemini, now: noon)!
        XCTAssertTrue(said.hasSuffix(" 3 models have reached their daily limit; the first is back at 8:00 am."), said)
    }

    func testGoogleIsNamedOnlyForGemini() async {
        let u = store()
        await ask(u, "claude", 200, at: noon, service: .anthropic)
        let said = u.answer(to: "how many questions have i used today", home: .anthropic, now: noon)!
        XCTAssertFalse(said.contains("Google"), said)
        XCTAssertTrue(said.hasSuffix("I can't see what is left for this key."), said)
    }

    func testARefusedSettingThatIsAskedAgainIsNotAQuestion() async {
        let u = store(), body = Data("Thinking level is not supported".utf8)
        _ = try? await u.counted(.gemini, "a", retried: "thinking", now: { self.noon }) { (400, body) }
        await ask(u, "a", 200, at: noon)
        let t = u.today(now: noon)!.first!.tally
        XCTAssertEqual([t.used, t.failed], [1, 0])
        await ask(u, "a", 400, body, at: noon)
        XCTAssertEqual(u.today(now: noon)!.first!.tally.failed, 1, "not asked again, so it failed")
    }

    func testRestingAfterFailuresIsNotCalledALimit() async {
        let u = store()
        await ask(u, "a", 500, at: noon)
        await ask(u, "a", 500, at: noon)
        let e = u.restated(JarvisError(message: "no price", next: true), .gemini, ["a", "b"], now: noon)
        XCTAssertEqual(e.why, "isn't working right now")
        XCTAssertEqual(e.back, "Gemini is likely to work again at 8:02 pm.")
    }

    @MainActor func testWhenEveryServiceFailsTheReturnTimeIsStillSaid() async {
        var asked = 0
        let route = [ModelChoice.Stop(service: .gemini, models: ["a"]), ModelChoice.Stop(service: .anthropic, models: ["b"])]
        do {
            _ = try await Agent.run("hello", session: ToolSession(), route: route, model: { _ in
                asked += 1
                if asked == 1 { throw JarvisError(message: "m", next: true, why: "is at its usage limit", back: "Gemini is likely to work again at 8:00 pm.") }
                throw JarvisError(message: "n", next: true, why: "refused your key")
            })
            XCTFail("something answered")
        } catch {
            let said = (error as? JarvisError)?.message ?? ""
            XCTAssertTrue(said.hasSuffix("refused your key. Gemini is likely to work again at 8:00 pm."), said)
        }
    }

    @MainActor func testAModelAlfredMovedToIsNotTheOwnersChoice() {
        let s = Settings.shared, old = (s.model, s.autoModel)
        defer { s.model = old.0; s.autoModel = old.1 }
        (s.autoModel, s.model) = ("x", "x")
        XCTAssertEqual(s.ownersModel, "")
        s.model = "y"
        XCTAssertEqual(s.ownersModel, "y")
        s.model = "x"
        XCTAssertEqual(s.ownersModel, "x", "picked by hand now")
    }

    /// Models without a price would only be refused, so the resting one that can be asked is.
    func testAModelTheMeterRefusesIsNoWayRoundARestingOne() async throws {
        try Spending.shared.setPrice("custom:priced-rest", ModelPrice(inputMicrosPerMillion: 0, outputMicrosPerMillion: 0))
        let u = store(), models = ["priced-rest", "unpriced"]
        func mayCall(_ m: String) -> Bool { Spending.shared.mayCall(Spending.modelKey(.custom, m)) }
        await ask(u, "priced-rest", 500, at: noon, service: .custom)
        await ask(u, "priced-rest", 500, at: noon, service: .custom)
        XCTAssertEqual(u.queue(.custom, models, now: noon, asks: mayCall), [0])
        XCTAssertEqual(u.queue(.custom, ["unpriced"], now: noon, asks: mayCall), [0], "the meter says why")
    }
}
