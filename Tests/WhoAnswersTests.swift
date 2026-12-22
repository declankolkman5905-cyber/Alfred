import XCTest
import UltronKit
@testable import Jarvis

/// Three brains: a small local one, the service in Settings, and Claude for hard research.
final class WhoAnswersTests: XCTestCase {
    private typealias Stop = ModelChoice.Stop
    private let zero = ModelPrice(inputMicrosPerMillion: 0, outputMicrosPerMillion: 0)
    private let cheap = ModelPrice(inputMicrosPerMillion: 100_000, outputMicrosPerMillion: 400_000)
    private let dear = ModelPrice(inputMicrosPerMillion: 3_000_000, outputMicrosPerMillion: 15_000_000)
    private let sonnet = "anthropic:claude-sonnet-5-6", small = "custom:qwen3:0.6b"

    /// Everything saved and switched on.
    private func all(_ change: (inout WhoAnswers.Facts) -> Void = { _ in }) -> WhoAnswers.Facts {
        var f = WhoAnswers.Facts(home: .gemini, homeModels: ["gemini-flash-latest"], others: true, freeOnly: false, claudeOn: true, localOn: true,
                                 localModel: "qwen3:0.6b", localAddress: true, keys: [.gemini, .anthropic, .openai],
                                 prices: ["gemini:gemini-flash-latest": zero, "anthropic:claude-haiku-5-5": cheap, sonnet: dear, "openai:gpt-5.4-mini": cheap, small: zero])
        change(&f)
        return f
    }
    private func names(_ stops: [Stop]) -> [Provider] { stops.map { $0.service } }

    func testEachKindHasItsBrain() {
        XCTAssertEqual(names(WhoAnswers.route(.everyday, .everyday, all())), [.custom, .gemini])
        XCTAssertEqual(names(WhoAnswers.route(.everyday, .more, all())), [.gemini])
        XCTAssertEqual(names(WhoAnswers.route(.careful, .plain, all())), [.gemini, .custom])
        XCTAssertEqual(names(WhoAnswers.route(.hard, .more, all())), [.anthropic, .gemini])
        // As installed: nothing but the service in Settings.
        let fresh = WhoAnswers.Facts(homeModels: ["g"], keys: [.gemini, .anthropic], prices: [sonnet: dear, small: zero])
        for kind in [ModelChoice.Kind.everyday, .careful, .hard] { XCTAssertEqual(names(WhoAnswers.route(kind, .everyday, fresh)), [.gemini]) }
    }

    /// All combinations of the service in Settings, switches, keys, prices and limits.
    func testNoCombinationSpendsMoreThanItMay() {
        let homes: [(Provider, [String])] = [(.gemini, ["gemini-flash-latest"]), (.anthropic, Provider.anthropic.models), (.openai, ["gpt-5.4-mini"]), (.custom, ["llama"])]
        var seen = 0, claude = 0
        for (home, models) in homes { for bits in 0..<1024 {
            func bit(_ i: Int) -> Bool { bits & (1 << i) != 0 }
            for homePrice in [nil, zero, cheap, dear] {
                let f = all {
                    ($0.home, $0.homeModels, $0.others, $0.freeOnly, $0.claudeOn, $0.localOn) = (home, models, bit(0), bit(1), bit(2), bit(3))
                    $0.keys = Set([(4, Provider.anthropic), (5, .openai)].filter { bit($0.0) }.map { $0.1 } + [.gemini])
                    if !bit(6) { $0.prices[self.sonnet] = nil }
                    if !bit(7) { $0.full = [self.sonnet] }
                    $0.localRests = bit(8)
                    if bit(9) { $0.prices[self.small] = self.cheap }
                    $0.prices[Spending.modelKey(home, models[0])] = homePrice
                }
                for kind in [ModelChoice.Kind.everyday, .careful, .hard] { for fit in [WhoAnswers.Fit.everyday, .plain, .more] {
                    let stops = WhoAnswers.route(kind, fit, f), what = "\(home) \(bits) \(kind) \(fit) \(stops)"
                    seen += 1
                    // One line per broken rule, or a wrong rule would print thousands.
                    func rule(_ ok: Bool, _ name: String) -> Bool { if !ok { XCTFail(name + ": " + what) }; return ok }
                    guard rule(!stops.isEmpty, "nobody answers"), rule(Set(names(stops)).count == stops.count || home == .anthropic, "asked twice") else { return }
                    for s in stops where s.service != home {
                        let price = f.price(s.service, s.models[0])
                        guard rule(!f.freeOnly || (price == self.zero && SpendRules.canBeFree(Spending.modelKey(s.service, s.models[0]))), "paid while free only") else { return }
                        guard rule(price != nil, "no price"), rule(f.others, "other service while off") else { return }
                    }
                    for s in stops where s.service == .anthropic && (home != .anthropic || s.kind == .hard && s.models == ["claude-sonnet-5-6"]) {
                        claude += 1
                        guard rule(kind == .hard && f.claudeOn && !f.freeOnly && bit(4) && bit(6) && bit(7), "Claude uninvited") else { return }
                    }
                    if stops.contains(where: { $0.kind == .local }) {
                        guard rule(f.localOn && fit != .more && !f.localRests && !bit(9) && home != .custom, "local AI uninvited") else { return }
                    }
                    // In the order they are tried, no price goes up; the free local AI in front doesn't count.
                    // A model without a price is refused by the meter.
                    let prices = stops.filter { $0.kind != .local }.flatMap { s in s.models.compactMap { f.price(s.service, $0) } }
                    for (a, b) in zip(prices, prices.dropFirst()) { guard rule(WhoAnswers.costsNoMore(b, than: a), "dearer") else { return } }
                } }
            }
        } }
        XCTAssertEqual(seen, 4 * 1024 * 4 * 9)
        XCTAssertGreaterThan(claude, 0)
    }

    func testADearerServiceNeverStepsIn() {
        // Gemini is free, ChatGPT and Claude are not.
        XCTAssertEqual(names(WhoAnswers.route(.careful, .more, all())), [.gemini])
        // ChatGPT in Settings: free Gemini may follow it.
        let openai = all { ($0.home, $0.homeModels) = (.openai, ["gpt-5.4-mini"]) }
        XCTAssertEqual(names(WhoAnswers.route(.careful, .more, openai)), [.openai, .gemini])
        // Nothing that charges follows a service whose price is unknown.
        XCTAssertEqual(names(WhoAnswers.route(.careful, .more, all { $0.prices["gemini:gemini-flash-latest"] = nil })), [.gemini])
        // Within one service too.
        XCTAssertEqual(WhoAnswers.home(.everyday, all { ($0.home, $0.homeModels) = (.anthropic, Provider.anthropic.models) }).models, ["claude-haiku-5-5"])
    }

    func testTheLimitLeavesRoomOrNot() {
        let prices = [sonnet: dear, small: zero]
        XCTAssertEqual(WhoAnswers.full(prices, room: nil), [sonnet, small], "stopped, or no limit set")
        XCTAssertEqual(WhoAnswers.full(prices, room: 5_000_000), [])
        XCTAssertEqual(WhoAnswers.full(prices, room: 100_000), [sonnet])
        XCTAssertEqual(WhoAnswers.full(prices, room: -1), [sonnet], "a free one still goes")
        XCTAssertEqual(names(WhoAnswers.route(.hard, .more, all { $0.full = [self.sonnet] })), [.gemini])
    }

    func testSettingsSayWhoAnswersAndWhy() {
        XCTAssertEqual(WhoAnswers.lines(all()), ["Everyday talk: the small local AI.", "Questions and tasks: Gemini.", "Hard research: Claude."])
        XCTAssertEqual(WhoAnswers.lines(all { ($0.claudeOn, $0.localOn) = (false, false) }),
                       ["Everyday talk: Gemini, because the small local AI is off.", "Questions and tasks: Gemini.", "Hard research: Gemini, because Claude is off."])
        XCTAssertTrue(WhoAnswers.lines(all { $0.freeOnly = true })[2].hasSuffix("because only free services are allowed."))
        XCTAssertTrue(WhoAnswers.lines(all { $0.keys = [] })[1].contains("no key yet"))
        XCTAssertTrue(WhoAnswers.lines(all { $0.prices[self.small] = nil })[0].contains("no price yet"))
        XCTAssertTrue(WhoAnswers.lines(all { ($0.home, $0.homeModels, $0.freeOnly) = (.anthropic, Provider.anthropic.models, true) })[1].contains("only free services"))
    }

    // MARK: the owner's words

    private func first(_ words: String) -> Stop? {
        guard case .go(let stops) = ModelChoice.plan(words, names: ["alfred"], facts: all(), last: nil) else { return nil }
        return stops.first
    }

    func testEverydayWords() {
        for w in ["Hello", "Good morning, Alfred", "Alfred, how are you today?", "How are you, Alfred?", "Tell me a joke", "Tell me a fun fact", "What is the capital of France?",
                  "What's the opposite of brave?", "What does serendipity mean?", "What is a quark?", "Who wrote Emma?", "Who painted the Mona Lisa?",
                  "Why is the sky blue?", "Why do cats purr?", "How do you spell necessary?", "What rhymes with orange?", "Hey Alfred, please define hubris",
                  "Rephrase: I am sorry that we were late", "How many legs has a spider?"] {
            XCTAssertEqual(first(w)?.kind, .local, w)
        }
    }

    func testMediumAndUnclearWordsGoToGemini() {
        for w in ["What's the weather?", "Who is the president of France?", "What is the time?", "Remind me to call Mum", "Text Sam I'm late", "What's on my calendar?",
                  "What is this?", "What does that mean?", "And why?", "Go on", "Who won the match?", "What is the price of gold?", "Compare Rome and Paris",
                  "Set a timer for ten minutes", "Rephrase: see you soon, and send it to Anna", "What is my name?", "How many emails are in a folder?",
                  "What is a good restaurant nearby?", "Hello, what's on today?", "Tell me a joke and then call Dad", "Do the thing", "Dim the lights", "Wake me at seven", "Quelle heure est-il ?",
                  "What is 17 times 23?", "Summarise https://a.example", "What is a safe dose?", "", "Who wrote Emma? Who painted it? Who paid?",
                  "Ask Gemini who wrote Emma", "Rephrase " + String(repeating: "word ", count: 90)] {
            XCTAssertEqual(first(w)?.service, .gemini, w)
        }
        // With a picture or anything else along, even the clearest words.
        guard case .go(let stops) = ModelChoice.plan("Hello", names: [], facts: all(), more: true, last: nil) else { return XCTFail("no plan") }
        XCTAssertEqual(names(stops), [.gemini])
    }

    func testHardWordsGoToClaude() {
        for w in ["Think hard: is it safer?", "Give me the pros and cons of solar power", "Analyse the fall of Rome", "Explain inflation in depth", "Think carefully about chess"] {
            XCTAssertEqual(first(w), Stop(service: .anthropic, models: ["claude-sonnet-5-6"], kind: .hard), w)
        }
    }

    // MARK: the small local AI

    private let local = Stop(service: .custom, models: ["qwen3:0.6b"], kind: .local)
    private let gemini = Stop(service: .gemini, models: ["g"])

    private func run(_ words: String = "Who wrote Emma?", _ route: [Stop]? = nil, history: Bool = false,
                     model: @escaping (Conversation) async throws -> LLMReply) async -> (asked: [Provider], text: String?, error: Error?) {
        LocalBrain.note(failed: false)
        defer { LocalBrain.note(failed: false) }
        let asked = Asked()
        do {
            let out = try await Agent.run(words, useHistory: history, session: ToolSession(), route: route ?? [local, gemini], model: { c in
                asked.list.append(c.stop.service)
                return try await model(c)
            })
            return (asked.list, out.text, nil)
        } catch { return (asked.list, nil, error) }
    }
    private final class Asked { var list: [Provider] = [] }

    @MainActor func testTheLocalAIAnswersWithoutANotice() async {
        let r = await run { _ in LLMReply(text: "<think>\nHmm, Austen?\n</think>\n\nJane Austen, master.", calls: []) }
        XCTAssertEqual(r.asked, [.custom])
        XCTAssertEqual(r.text, "Jane Austen, master.")
    }

    @MainActor func testGarbageAndErrorsFallThroughToGeminiOnce() async {
        let was = Settings.shared.providerRaw
        Settings.shared.providerRaw = "gemini"
        defer { Settings.shared.providerRaw = was }
        let bad = [LLMReply(text: "", calls: []), LLMReply(text: "<think>only thinking</think>", calls: []), LLMReply(text: "<think>never ends", calls: []),
                   LLMReply(text: "Jane Au", calls: [], ending: .cutOff), LLMReply(text: "?!…", calls: []), LLMReply(text: "<|im_start|>assistant", calls: []),
                   LLMReply(text: "Done.", calls: [ToolCall(id: "1", name: "web_search", args: [:])])]
        for b in bad {
            let r = await run { c in c.stop.kind == .local ? b : LLMReply(text: "Jane Austen.", calls: []) }
            XCTAssertEqual(r.asked, [.custom, .gemini], b.text)
            XCTAssertEqual(r.text, "Jane Austen.", "no word about the local AI")
        }
        for e in [JarvisError(message: "I can't reach the internet right now."), JarvisError(message: SpendRules.noPriceSentence, next: true)] {
            let r = await run { c in
                if c.stop.kind == .local { throw e }
                return LLMReply(text: "Jane Austen.", calls: [])
            }
            XCTAssertEqual(r.asked, [.custom, .gemini])
            XCTAssertEqual(r.text, "Jane Austen.")
        }
        // Gemini's own failure is what the owner hears.
        let both = await run { _ in throw JarvisError(message: "limit", next: true, why: "is at its usage limit") }
        XCTAssertEqual(both.asked, [.custom, .gemini])
        XCTAssertEqual((both.error as? JarvisError)?.message, "limit")
    }

    @MainActor func testASlowLocalAIIsNotWaitedFor() async {
        XCTAssertEqual(LocalBrain.patience, 4)
        let began = Date()
        let r = await LocalBrain.$patience.withValue(0.2) {
            await run { c in
                if c.stop.kind == .local { try await Task.sleep(nanoseconds: 10_000_000_000) }
                return LLMReply(text: "Jane Austen.", calls: [])
            }
        }
        XCTAssertEqual(r.asked, [.custom, .gemini])
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
    }

    func testStopDuringTheLocalAnswerAsksNobodyElse() async {
        let r = await Task { await self.run { _ in throw CancellationError() } }.value
        XCTAssertEqual(r.asked, [.custom])
        XCTAssertTrue(r.error is CancellationError)
        XCTAssertFalse(LocalBrain.rests)
    }

    func testTwoFailuresInARowMeanFiveMinutesRest() {
        var h = LocalBrain.Health()
        let now = Date()
        h.note(failed: true, at: now)
        XCTAssertFalse(h.rests(at: now))
        h.note(failed: false, at: now)
        h.note(failed: true, at: now)
        XCTAssertFalse(h.rests(at: now), "not in a row")
        h.note(failed: true, at: now)
        XCTAssertTrue(h.rests(at: now.addingTimeInterval(299)))
        XCTAssertFalse(h.rests(at: now.addingTimeInterval(301)))
        XCTAssertEqual(names(WhoAnswers.route(.everyday, .everyday, all { $0.localRests = true })), [.gemini])
    }

    @MainActor func testTheLocalAIGetsNothingPersonal() async {
        let s = Settings.shared, store = MemoryStore.shared, facts = store.facts, was = (s.callMe, s.homeCity, s.helpers, s.shareContextWithAI)
        store.clearHistory()
        defer { store.facts = facts; store.clearHistory(); (s.callMe, s.homeCity, s.helpers, s.shareContextWithAI) = was }
        (s.callMe, s.homeCity, s.helpers, s.shareContextWithAI) = ("Zelda", "Springfield", [Helper(name: "Garage", about: "opens it")], true)
        store.facts = [Fact(text: "The hint is Rex", date: Date())]
        store.addTurn("My calendar?", "Dentist at three", outside: false, service: .custom, isPrivate: true, memories: false)
        store.addTurn("What's my hint?", "It is Fido", outside: false, service: .gemini, isPrivate: false, memories: true)
        store.addTurn("Any news?", "Someone wrote this", outside: true, service: .gemini, isPrivate: false, memories: false)
        store.addTurn("Old one", "Unmarked", outside: false)
        store.addTurn("What is a quark?", "A tiny particle", outside: false, service: .gemini, isPrivate: false, memories: false)
        var sent = "", tools = -1, noTools = false, later = ""
        _ = await run(history: true) { c in
            guard c.stop.kind == .local else { later = c.system + "\(c.tools.map { $0.name })"; return LLMReply(text: "Austen.", calls: []) }
            (sent, tools, noTools) = (c.system + "\(c.msgs)", c.tools.count, c.noTools)
            return LLMReply(text: "", calls: [])
        }
        for secret in ["Zelda", "Springfield", "Garage", "Rex", "Dentist", "Fido", "Someone wrote", "Unmarked", "look_at_screen"] { XCTAssertFalse(sent.contains(secret), secret) }
        XCTAssertTrue(sent.contains("A tiny particle") && sent.contains("Who wrote Emma?"), sent)
        XCTAssertEqual(tools, 0)
        XCTAssertTrue(noTools)
        // Gemini then gets the question as if it had been asked first.
        XCTAssertTrue(later.contains("Rex") && later.contains("search_memory") && later.contains("call look_at_screen"))
    }

    func testAPaidServiceOverItsLimitGivesWayToACheaperOne() async {
        let claude = Stop(service: .anthropic, models: ["c"], kind: .hard)
        let limit = SpendRules.refusal(.refused(reason: "spend_limit"))
        XCTAssertTrue(limit.overLimit)
        XCTAssertFalse(SpendRules.refusal(.refused(reason: "agent_slots_exhausted")).overLimit)
        let r = await run("think hard", [claude, Stop(service: .gemini, models: ["g"], kind: .fallback)]) { c in
            if c.stop.service == .anthropic { throw JarvisError(message: limit.message, overLimit: true) }
            return LLMReply(text: "Yes.", calls: [])
        }
        XCTAssertEqual(r.asked, [.anthropic, .gemini])
        XCTAssertTrue(r.text?.hasPrefix("Claude is over your spending limit, so Gemini answered") == true, r.text ?? "")
    }

    @MainActor private func say(_ words: String, _ route: [Stop], history: Bool = true) async throws -> ToolSession {
        let session = ToolSession()
        let out = try await Agent.run(words, useHistory: history, session: session, route: route) { _ in LLMReply(text: "Very good.", calls: []) }
        MemoryStore.shared.addTurn(words, out.text, outside: out.carriesOthersWords, service: out.service, isPrivate: out.isPrivate,
                                   memories: out.memories, local: out.local)
        return session
    }

    @MainActor func testALocalAnswerDoesNotMarkWhatFollows() async throws {
        let store = MemoryStore.shared, was = Settings.shared.providerRaw
        Settings.shared.providerRaw = "gemini"
        store.clearHistory()
        defer { Settings.shared.providerRaw = was; store.clearHistory() }
        _ = try await say("Hello", [local, gemini])
        for w in ["Call Mum", "Call Dad"] {
            let s = try await say(w, [gemini])
            XCTAssertFalse(s.followsOutside || s.outsideInHistory, w)
            XCTAssertTrue(store.turns.last.map(LocalBrain.isHarmless) ?? false, w)
        }
        // Outside words stay in front through a local answer.
        store.clearHistory()
        store.addTurn("Any news?", "Someone wrote this", outside: true, service: .gemini, isPrivate: false, memories: false)
        _ = try await say("Hello", [local, gemini])
        let s = try await say("Call them", [gemini])
        XCTAssertTrue(s.followsOutside && s.outsideInHistory)
    }

    func testASecondPartOrSomethingOfTheOwnersGoesToGemini() {
        for w in ["Define love then wake Sarah up", "Spell Mississippi then whatsapp John", "What's the meaning of the letter from school", "What is the word for the wifi",
                  "Define love, wake Sarah", "Define love wake Sarah up", "What is the capital of France. Dim the lamps", "What is the meaning of the note on the fridge"] {
            XCTAssertEqual(WhoAnswers.fit(w, names: ["alfred"]), .more, w)
        }
        // Only a short object is taken to be a plain fact.
        XCTAssertEqual(WhoAnswers.fit("Define love dim the lamps", names: []), .more)
        XCTAssertNotEqual(WhoAnswers.fit("What is the meaning of the thing on the fridge", names: []), .everyday)
        for w in ["Define serendipity", "What is the meaning of life?", "What is a word for happy?", "What is the capital of the Ivory Coast?"] {
            XCTAssertEqual(WhoAnswers.fit(w, names: ["alfred"]), .everyday, w)
        }
    }

    func testSettingsNameTheScreenAndTheKey() {
        XCTAssertEqual(WhoAnswers.lines(all { $0.screenAlways = true })[0], "Everyday talk: Gemini, because Alfred is set to always look at the screen.")
        XCTAssertTrue(WhoAnswers.lines(all { ($0.localAddress, $0.localKeyed) = (false, true) })[0].contains("a key is saved"))
    }

    func testTheLocalAICallsTheOwnerAsAsked() {
        XCTAssertTrue(LocalBrain.system(callMe: "Madam").contains("as madam."))
        for c in ["", "Zelda"] {
            let text = LocalBrain.system(callMe: c)
            XCTAssertTrue(text.contains("no honorific"), c)
            XCTAssertFalse(text.contains("master") || text.contains("Zelda"), c)
        }
    }

    // MARK: addresses

    func testPlainHTTPOnlyOnTheOwnNetwork() {
        for a in ["http://localhost:11434/v1", "http://127.0.0.1:11434/v1", "http://192.168.1.20:11434/v1", "http://10.0.0.5/v1", "http://172.16.0.1/v1", "http://172.31.255.1",
                  "http://my-mac.local:11434/v1/", "HTTP://My-Mac.LOCAL/v1", "http://[::1]:11434/v1", "http://[fd12:3456::1]:11434/v1", "https://ai.example/v1", "https://8.8.8.8/v1"] {
            XCTAssertNil(ServerAddress.problem(a, keyed: false), a)
        }
        for a in ["http://127.0.0.1.evil.com/v1", "http://localhost.evil.com", "http://localhost@evil.com/v1", "http://192.168.1.20@evil.com", "http://user:pw@192.168.1.20/v1",
                  "https://user@ai.example/v1", "http://2130706433/v1", "http://0x7f000001", "http://0x7f.0.0.1", "http://0177.0.0.1", "http://127.1", "http://010.0.0.1", "http://192.168.1.256",
                  "http://172.32.0.1", "http://172.15.0.1", "http://192.169.1.1", "http://11.0.0.1", "http://169.254.1.1", "http://0.0.0.0", "http://8.8.8.8/v1", "http://ai.example/v1",
                  "http://[fe80::1]", "http://[2001:db8::1]", "http://[fc00::1]", "http://[::ffff:8.8.8.8]", "http://[::ffff:192.168.1.1]", "http://[fd00::1%25en0]", "http://evil.com/.local",
                  "http://evil.com#.local", "http://evil.com?.local", "http://evil.com\\.local", "http://.local", "http://local", "http://evil.local.com", "http://evil%2ecom.local",
                  "http://１２７.0.0.1", "http://192。168。1。1", "ftp://192.168.1.20", "file:///etc", "javascript:alert(1)", "192.168.1.20:11434/v1", "http://", "", "http://<your computer>:11434/v1"] {
            XCTAssertNotNil(ServerAddress.problem(a, keyed: false), a)
        }
        XCTAssertEqual(ServerAddress.problem("http://192.168.1.20/v1", keyed: true), ServerAddress.keyNeedsHTTPS)
        XCTAssertNil(ServerAddress.problem("https://ai.example/v1", keyed: true))
    }

    func testTheNewSwitchesAreOffOnAnOldInstall() {
        let d = UserDefaults.standard, keys = ["claudeForHard", "localForEveryday", "localModel"], was = keys.map { d.object(forKey: $0) }
        defer { for (k, v) in zip(keys, was) { d.set(v, forKey: k) } }
        keys.forEach { d.removeObject(forKey: $0) }
        let s = Settings()
        XCTAssertFalse(s.claudeForHard || s.localForEveryday)
        XCTAssertEqual(s.localModel, "")
    }
}
