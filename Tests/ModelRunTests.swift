import XCTest
@testable import Jarvis
import UltronKit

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

    // MARK: what stays with one service

    private let opinion = ModelChoice.Stop(service: .anthropic, models: ["c"], kind: .opinion)

    /// The text of the last message a run sends to Claude.
    private func sentToClaude(_ stop: ModelChoice.Stop) async -> String {
        var text = ""
        _ = await run("what does claude think", stops: [stop], history: true) { c, _ in
            text = c.msgs.last?["content"] as? String ?? ""
            return LLMReply(text: "I agree.", calls: [])
        }
        return text
    }

    func testAnOpinionGetsTheQuestionButNoAnswerThatMayRepeatMemories() async {
        let store = MemoryStore.shared
        store.clearHistory()
        defer { store.clearHistory() }
        for memories in [true, nil] {
            store.addTurn("What's my hint?", "It is Rex.", outside: false, service: .gemini, isPrivate: false, memories: memories)
            let text = await sentToClaude(opinion)
            XCTAssertTrue(text.contains("What's my hint?") && text.contains("held back"), text)
            XCTAssertFalse(text.contains("Rex"), text)
        }
        store.addTurn("Who wrote Emma?", "Jane Austen.", outside: false, service: .gemini, isPrivate: false, memories: false)
        let text = await sentToClaude(opinion)
        XCTAssertTrue(text.contains("Jane Austen."), text)
    }

    func testAnAnswerIsMarkedWhenMemoriesWereInFrontOfTheService() async {
        let store = MemoryStore.shared, facts = store.facts, diary = store.diary, share = Settings.shared.shareContextWithAI
        store.clearHistory()
        defer { store.facts = facts; store.diary = diary; store.clearHistory(); Settings.shared.shareContextWithAI = share }
        Settings.shared.shareContextWithAI = true
        (store.facts, store.diary) = ([Fact(text: "The hint is Rex", date: Date())], [])
        let with = await run(stops: [gemini]) { _, _ in LLMReply(text: "Hello.", calls: []) }
        XCTAssertEqual(with.out?.memories, true)
        store.facts = []
        let without = await run(stops: [gemini]) { _, _ in LLMReply(text: "Hello.", calls: []) }
        XCTAssertEqual(without.out?.memories, false)
        // An earlier answer that may repeat them passes the mark on.
        store.addTurn("What's my hint?", "It is Rex.", outside: false, service: .gemini, isPrivate: false, memories: true)
        let after = await run(stops: [gemini], history: true) { _, _ in LLMReply(text: "Rex.", calls: []) }
        XCTAssertEqual(after.out?.memories, true)
    }

    func testAServiceThatStepsInCannotReadMemories() async {
        var offered: [[String]] = []
        _ = await run { c, n in
            offered.append(c.tools.map { $0.name })
            if n == 1 { throw self.limit }
            return LLMReply(text: "Hello.", calls: [])
        }
        XCTAssertEqual(offered.count, 2)
        XCTAssertTrue(ModelChoice.memoryTools.isSubset(of: Set(offered.first ?? [])))
        XCTAssertEqual(Set(offered.first ?? []).subtracting(offered.last ?? []), ModelChoice.memoryTools)
        // Asking for one anyway is refused.
        let r = await run { c, n in
            if n == 1 { throw self.limit }
            if n == 2 { return LLMReply(text: "", calls: [ToolCall(id: "1", name: "search_memory", args: ["query": "hint"])]) }
            return LLMReply(text: "\(c.msgs.last ?? [:])", calls: [])
        }
        XCTAssertFalse(r.out?.text.contains("<untrusted source=\"saved memory\"") ?? true, r.out?.text ?? "")
        XCTAssertEqual(r.out?.isPrivate, false)
    }

    func testASummaryOfPrivateExchangesStaysWithItsService() async {
        let store = MemoryStore.shared, diary = store.diary
        let home = Settings.shared.provider, other: Provider = home == .anthropic ? .gemini : .anthropic
        defer { store.diary = diary; store.clearHistory() }
        /// The kept line after 41 exchanges, of which `secret` were private to `service`.
        func kept(_ service: Provider, secret: Range<Int>) async -> Diary? {
            store.diary = []
            store.clearHistory()
            for i in 0..<41 { store.addTurn("q\(i)", "a\(i)", outside: false, service: service, isPrivate: secret.contains(i), memories: false) }
            await store.compact { _ in "Dentist at three" }
            return store.diary.last
        }
        _ = await kept(home, secret: 3..<4)
        XCTAssertTrue(store.earlierNote(for: home).text.contains("Dentist"))
        XCTAssertFalse(store.earlierNote(for: other).text.contains("Dentist"))
        XCTAssertTrue(store.search("dentist", for: home).contains("Dentist"))
        XCTAssertFalse(store.search("dentist", for: other).contains("Dentist"))
        _ = await kept(home, secret: 0..<0)
        XCTAssertTrue(store.earlierNote(for: other).text.contains("Dentist"))
        // Nothing the service in Settings may read: only the owner's words are kept, for the service they went to.
        let theirs = await kept(other, secret: 0..<41)
        XCTAssertTrue(theirs?.text.hasPrefix("Topics: q0 | q1") == true, theirs?.text ?? "")
        XCTAssertFalse(store.earlierNote(for: home).text.contains("Topics"))
        XCTAssertTrue(store.earlierNote(for: other).text.contains("Topics"))
        // Another model's answers in it are outside content.
        let mixed = await kept(other, secret: 0..<0)
        XCTAssertEqual(mixed?.carriesOthersWords, true)
    }

    func testAnotherServicesOldAnswerIsNotShownAsThisOnesOwn() throws {
        let url = Files.root.appendingPathComponent("history.json"), before = try? Data(contentsOf: url)
        defer { if let before { try? before.write(to: url) } else { try? FileManager.default.removeItem(at: url) } }
        Files.write("history.json", [Turn(u: "Who wrote Emma?", a: "Jane Austen", date: Date().addingTimeInterval(-86_400), outside: false,
                                          service: Provider.anthropic.rawValue, isPrivate: false, memories: false)])
        let store = MemoryStore()
        store.diary = []
        let own = store.earlierNote(for: .anthropic), theirs = store.earlierNote(for: .gemini)
        XCTAssertTrue(own.text.contains("you: \"Jane Austen\""), own.text)
        XCTAssertFalse(own.outside)
        XCTAssertTrue(theirs.text.contains("another AI service (quoted data): \"Jane Austen\""), theirs.text)
        XCTAssertTrue(theirs.outside)
    }

    @MainActor func testALineNoServiceWroteIsNoExchange() async {
        let store = MemoryStore.shared, s = Settings.shared, free = s.freeOnly, home = s.providerRaw
        store.clearHistory()
        defer { store.clearHistory(); s.freeOnly = free; s.providerRaw = home }
        (s.providerRaw, s.freeOnly) = ("gemini", true)
        store.addTurn("Read me the news", "Someone wrote this.", outside: true, service: .gemini, isPrivate: false, memories: false)
        let said = await Assistant.shared.answer("ask Claude who wrote Emma", speak: false)
        XCTAssertTrue(said.contains("free"), said)
        XCTAssertEqual(store.turns.map { $0.u }, ["Read me the news"])
    }

    func testThePilotAsksAfterAPrivateExchange() async {
        let store = MemoryStore.shared
        store.clearHistory()
        defer { store.clearHistory() }
        for secret in [true, false] {
            store.clearHistory()
            store.addTurn("What's Mum's number?", "555 0100", outside: false, service: .gemini, isPrivate: secret, memories: false)
            let session = ToolSession()
            _ = try? await Agent.run("play chess for me", session: session, route: [gemini], model: { _ in LLMReply(text: "Yes.", calls: []) })
            XCTAssertEqual(session.privateInHistory, secret)
        }
        XCTAssertEqual(ConsentPolicy.decide("start_pilot", OriginFacts(sharingOff: true), mode: "smart"), .run)
        XCTAssertEqual(ConsentPolicy.decide("start_pilot", OriginFacts(privateInHistory: true, sharingOff: true), mode: "smart"), .ask)
        XCTAssertEqual(ConsentPolicy.decide("start_pilot", OriginFacts(privateData: true, sharingOff: true), mode: "smart"), .ask, "a location read in this request")
    }

    // MARK: a locked iPhone

    func testALockedIPhoneTellsNothingPersonal() async {
        let store = MemoryStore.shared, facts = store.facts, share = Settings.shared.shareContextWithAI
        store.clearHistory()
        defer { store.facts = facts; store.clearHistory(); Settings.shared.shareContextWithAI = share }
        Settings.shared.shareContextWithAI = true
        store.facts = [Fact(text: "The hint is Rex", date: Date())]
        store.addTurn("My calendar?", "Dentist at three", outside: true, service: .gemini, isPrivate: true, memories: true)
        store.addTurn("Who wrote Emma?", "Jane Austen", outside: false, service: .gemini, isPrivate: false, memories: false)
        for locked in [true, false] {
            var sent = ""
            let r = await DeviceLock.$assumed.withValue(locked) {
                await run("and when", stops: [gemini], history: true) { c, n in
                    sent = c.system + "\(c.msgs)"
                    if n == 1 { return LLMReply(text: "", calls: [ToolCall(id: "1", name: "search_memory", args: ["query": "hint"])]) }
                    return LLMReply(text: "1815.", calls: [])
                }
            }
            XCTAssertEqual(sent.contains("Rex"), !locked)
            XCTAssertEqual(sent.contains("Dentist"), !locked)
            XCTAssertEqual(sent.contains("Jane Austen"), !locked, "no earlier exchange at all")
            XCTAssertEqual(sent.contains("iPhone is locked"), locked)
            XCTAssertEqual(r.out?.memories, !locked)
        }
    }

    func testPersonalLookUpsWaitWhileLocked() {
        for mode in ["smart", "always"] {
            for tool in ["list_events", "list_reminders", "find_contact", "get_location", "search_memory", "read_clipboard", "look_at_screen", "agent_file"] {
                XCTAssertEqual(ConsentPolicy.decide(tool, OriginFacts(screenMentioned: true, clipboardMentioned: true, locked: true), mode: mode), .ask, tool)
            }
        }
        for tool in ["get_weather", "set_timer", "set_alarm", "create_reminder", "flashlight", "stop_sharing"] {
            XCTAssertEqual(ConsentPolicy.decide(tool, OriginFacts(locked: true), mode: "smart"), .run, tool)
        }
        let env = ToolEnv(userText: "What's on?")
        env.session.locked = true
        XCTAssertTrue(env.waitingLine.contains("locked"))
    }

    // MARK: links of the pilot

    func testEveryLinkOfThePilotNeedsFaceIDAndIsShownWhole() {
        func open(_ s: String) -> OwnerApprovalRules.PilotOpen { OwnerApprovalRules.pilotOpen(URL(string: s)!) }
        XCTAssertEqual(open("https://lichess.org"), .web)
        for s in ["tel:5550100", "sms:5550100&body=hi", "mailto:a@b.example", "facetime:a", "facetime-audio:a", Tools.shortcutLink("Tea", "")] {
            guard case .ownerCheck = open(s) else { XCTFail(s); continue }
        }
        for s in ["http://a.example", "javascript:alert(1)", "file:///etc", "spotify:x", "data:text/plain,x"] { XCTAssertEqual(open(s), .refused, s) }
        let long = "https://a.example/?q=" + String(repeating: "x", count: 900) + "END"
        XCTAssertTrue(PilotController.summary(.openURL(URL(string: long)!)).hasSuffix("END"))
    }

    func testLetSomeoneKnowIsAskingForAMessage() {
        for w in ["let dad know dinner's ready", "Let my sister Anna know I'm late", "drop Sam a line", "tell Mum I'm late"] {
            XCTAssertTrue(ActionGate.askedToContact(w), w)
        }
        for w in ["let me know when it rains", "let us know the score", "don't let dad know", "Don\u{2019}t let my sister know about it", "I dropped a line of code"] {
            XCTAssertFalse(ActionGate.askedToContact(w), w)
        }
    }

    // MARK: what the last review found

    @MainActor func testTheAgendaIsNotReadOnALockedIPhone() async {
        let a = Assistant.shared
        a.log = []
        DeviceLock.$assumed.withValue(true) { a.handleNotification(["action": "arrival_brief"]) }
        for _ in 0..<100 where a.log.isEmpty { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(a.log.first?.text, "Unlock your iPhone and open Alfred for today's agenda, master.")
        a.voice.stop()
        a.log = []
    }

    @MainActor func testFindCheckmateWaitsForAnUnlockedIPhone() async throws {
        let r = try await DeviceLock.$assumed.withValue(true) { try await FindCheckmateIntent().perform() }
        XCTAssertEqual(r.value, DeviceLock.line)
    }

    @MainActor func testMemoriesCannotBeChangedOrGuessedWhileLocked() async {
        let store = MemoryStore.shared, facts = store.facts
        defer { store.facts = facts; store.save() }
        store.facts = [Fact(text: "The dentist is called Rex", date: Date())]
        for (tool, args) in [("forget", ["about": "dentist"]), ("forget", ["about": "zebra"]), ("remember", ["fact": "The dentist is called Max"])] {
            let env = ToolEnv(userText: "forget the dentist, remember the zebra")
            env.session.locked = true
            env.allowedTools = [tool]
            let said = await Tools.run(tool, args, env: env)
            XCTAssertTrue(said.contains(DeviceLock.line), said)
            XCTAssertFalse(said.contains("No matching"), said)
            XCTAssertEqual(store.facts.map { $0.text }, ["The dentist is called Rex"])
        }
    }

    @MainActor func testTheHomeCityIsNotUsedWhileLocked() async {
        let s = Settings.shared, city = s.homeCity, mode = s.approvalMode
        defer { s.homeCity = city; s.approvalMode = mode }
        (s.homeCity, s.approvalMode) = ("Springfield", "always")
        let env = ToolEnv(userText: "what's the weather")
        env.session.locked = true
        env.allowedTools = ["get_weather"]
        let said = await Tools.run("get_weather", [:], env: env)
        XCTAssertTrue(said.contains(DeviceLock.line), said)
    }

    @MainActor func testOldTextStaysWithTheServiceOfItsTime() {
        let s = Settings.shared, was = s.providerRaw, store = MemoryStore.shared, diary = store.diary
        defer { s.providerRaw = was; store.diary = diary; store.save(); store.clearHistory() }
        s.providerRaw = "gemini"
        store.diary = [Diary(text: "Talked about the clinic", period: "May")]
        store.save()
        Files.write("history.json", [Turn(u: "My number?", a: "555 0100", date: Date())])
        _ = MemoryStore()   // the first start after the update
        s.providerRaw = "openai"
        let later = MemoryStore()
        XCTAssertEqual(later.sessionTurns().map { $0.answeredBy }, [.gemini])
        XCTAssertEqual(later.diary.map { $0.answeredBy }, [.gemini])
    }

    @MainActor func testStopSharingWorksWithoutAnyAIService() async {
        for w in ["stop sharing", "stop sharing my screen", "end the screen share", "stop screen sharing now", "stop the share"] { XCTAssertTrue(Assistant.stopsSharing(w), w) }
        for w in ["stop sharing my location", "stop sharing memories", "share my screen", "stop the screen pilot", "stop"] { XCTAssertFalse(Assistant.stopsSharing(w), w) }
        let a = Assistant.shared
        a.log = []
        a.ask("Stop sharing, Alfred")
        for _ in 0..<100 where a.log.count < 2 { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(a.log.last?.text, "Sharing is already off, master.")
        a.voice.stop()
        a.log = []
    }

    @MainActor func testAPersonCalledAlfredCanBeCalled() {
        let v = Assistant.shared.voice
        for w in ["call alfred smith", "Tell Alfred Smith I'm late", "play jazz alfred"] { XCTAssertEqual(v.commandStart(w, from: 0), 0, w) }
        XCTAssertEqual(v.commandStart("alfred call mum", from: 0), 6)
        XCTAssertEqual(v.commandStart("play jazz no alfred call mum", from: 0), 19)
    }

    // MARK: thinking time, limits halfway, summaries

    func testQuestionsThatNeedWorkingOutGetMoreTime() {
        func kind(_ w: String, _ home: Provider = .gemini, _ models: [String] = ["a"]) -> ModelChoice.Kind? {
            guard case .go(let stops) = ModelChoice.plan(w, names: ["alfred"], facts: WhoAnswers.Facts(home: home, homeModels: models, claudeOn: true), last: nil) else { return nil }
            XCTAssertEqual(stops.count, 1, w)   // no second round with the same models
            XCTAssertEqual(stops[0].models, models, w)
            return stops[0].kind
        }
        for w in ["compare a lease with a loan", "Alfred, help me plan a week in Rome", "should I rent or buy", "what's my best move", "how do central banks use interest rates"] { XCTAssertEqual(kind(w), .careful, w) }
        for w in ["what's the weather in Leeds and do I need a coat", "tell Mum I'll be late", "what's the plan for today", "how does he do it"] { XCTAssertEqual(kind(w), .everyday, w) }
        XCTAssertEqual(kind("think hard about this"), .hard)
        XCTAssertEqual(kind("think hard about this", .anthropic, ["claude-opus-5-6"]), .hard, "the owner's own stronger choice stays")
        XCTAssertEqual([.everyday, .careful, .hard].map(ModelChoice.effort), ["low", "medium", "high"])
        XCTAssertTrue(ModelChoice.getsMemories(.careful))
    }

    func testWhatWasDoneBeforeALimitIsKept() async {
        let r = await run { _, n in
            if n == 2 { throw self.limit }
            return LLMReply(text: "", calls: [ToolCall(id: "1", name: "no_such_tool", args: [:])])
        }
        XCTAssertNil(r.error)
        XCTAssertTrue(r.out?.text.contains("part of the way") == true)
        XCTAssertEqual(r.out?.service, .gemini)
    }

    func testWhenAnotherModelOfTheServiceMayGoOn() {
        let late = JarvisError(message: "", next: true, why: Net.tooSlow)
        XCTAssertTrue(LLM.mayTryNext(limit, steps: 0, service: .anthropic, slow: false))
        XCTAssertFalse(LLM.mayTryNext(limit, steps: 1, service: .anthropic, slow: false))
        XCTAssertTrue(LLM.mayTryNext(limit, steps: 1, service: .gemini, slow: true))
        XCTAssertTrue(LLM.mayTryNext(late, steps: 0, service: .gemini, slow: false))
        XCTAssertFalse(LLM.mayTryNext(late, steps: 0, service: .gemini, slow: true))
        XCTAssertFalse(LLM.mayTryNext(JarvisError(message: "no"), steps: 0, service: .gemini, slow: false))
    }

    func testAnEmptyFirstAnswerLetsAnotherModelTry() {
        let empty = LLMReply(text: "", calls: [])
        XCTAssertNotNil(try? LLM.usable(empty))
        do { _ = try LLM.usable(empty, first: true); XCTFail("accepted") } catch { XCTAssertEqual((error as? JarvisError)?.next, true) }
        XCTAssertNotNil(try? LLM.usable(LLMReply(text: "", calls: [], ending: .cutOff), first: true))
    }

    func testStopEndsTheRemainingActions() async {
        let store = MemoryStore.shared, facts = store.facts
        defer { store.facts = facts; store.save() }
        store.facts = []
        let r = await Task { await self.run { _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return LLMReply(text: "", calls: [ToolCall(id: "1", name: "remember", args: ["fact": "I like tea"])])
        } }.value
        XCTAssertTrue(r.error is CancellationError)
        XCTAssertTrue(store.facts.isEmpty)
    }

    func testExchangesAreKeptUntilTheyAreSummedUp() async {
        let store = MemoryStore.shared, diary = store.diary, share = Settings.shared.shareContextWithAI
        defer { store.clearHistory(); store.diary = diary; store.save(); Settings.shared.shareContextWithAI = share }
        Settings.shared.shareContextWithAI = true
        store.clearHistory()
        func add(_ n: Int) { for i in 0..<n { store.addTurn("q\(i)", "a", outside: false, service: Settings.shared.provider, isPrivate: false, memories: false) } }
        add(41)
        await store.compact { _ in "" }
        XCTAssertEqual(store.turns.count, 41)
        await store.compact { _ in store.clearHistory(); return "gone" }
        XCTAssertEqual(store.turns.count, 41, "not again at once")
        add(6)
        await store.compact { _ in "Talked about tea" }
        XCTAssertEqual(store.turns.count, 22)
        XCTAssertEqual(store.diary.last?.text, "Talked about tea")
    }
}
