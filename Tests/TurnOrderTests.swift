import AVFoundation
import XCTest
@testable import Jarvis

/// The order of questions, doubles, and stopping, with a slow stand-in for the AI and one for speech.
@MainActor final class TurnOrderTests: XCTestCase {
    private let a = Assistant.shared, s = Settings.shared, store = MemoryStore.shared
    private var was: (alwaysListen: Bool, followUp: Bool, engine: String, mode: String, screen: String)!
    private var turns: [Turn] = [], facts: [Fact] = [], offline: () -> Bool = { false }, timers: [Helper] = []
    /// What the AI was asked, in order, and the questions it is still thinking about.
    private var asked: [String] = []
    private var held: Set<String> = []
    /// What was spoken aloud.
    private var lines: [AVSpeechUtterance] = []
    private var said: [String] { lines.map(\.speechString) }
    private var shown: [String] { a.log.map(\.text) }

    override func setUp() async throws {
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "the app must be on the screen")
        was = (s.alwaysListen, s.followUp, s.voiceEngine, s.approvalMode, s.screenMode)
        (turns, facts, offline, timers) = (store.turns, store.facts, OfflineBrain.shared.offline, s.helpers)
        (s.alwaysListen, s.followUp, s.voiceEngine, s.approvalMode, s.screenMode) = (false, false, "system", "smart", "auto")
        s.helpers = []
        store.clearHistory()
        store.facts = []
        OfflineBrain.shared.offline = { false }
        _ = OfflineBrain.shared.answerOffer("")
        a.pilotOpen = false
        a.voice.speaker = { [weak self] in self?.lines.append($0) }
        a.think = { [weak self] text, _, _ in try await self?.slow(text) ?? AgentOutcome(text: "", actions: []) }
        FirstStart.shared.close()   // on a fresh iPhone the guide is open, and "Talk" does nothing behind it
        a.patience = 60   // a slow Mac must not add "One moment" to the other tests
        a.cancelCurrent()
        a.log = []
    }

    override func tearDown() async throws {
        guard let was else { return }
        a.cancelCurrent()
        a.voice.stopSpeaking()
        try? await Task.sleep(nanoseconds: 100_000_000)
        a.voice.speaker = nil
        a.patience = 3
        a.think = { try await Agent.run($0, image: $1, session: $2) }
        a.pilotOpen = false
        (s.alwaysListen, s.followUp, s.voiceEngine, s.approvalMode, s.screenMode) = was
        s.helpers = timers
        OfflineBrain.shared.offline = offline
        store.clearHistory()
        store.facts = facts
        store.save()
        Files.write("history.json", turns)
        store.reload()
        a.log = []
    }

    private func slow(_ text: String) async throws -> AgentOutcome {
        asked.append(text)
        while held.contains(text) { try await Task.sleep(nanoseconds: 5_000_000) }
        return AgentOutcome(text: "Answer to \(text).", actions: [], service: .gemini)
    }

    @discardableResult
    private func until(_ what: String = "", _ condition: () -> Bool) async -> Bool {
        for _ in 0..<400 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "never: \(what)")
        return condition()
    }
    private func pause() async { try? await Task.sleep(nanoseconds: 250_000_000) }
    private func endSpeech() { if let u = lines.last { a.voice.speechSynthesizer(AVSpeechSynthesizer(), didFinish: u) } }

    // MARK: order

    func testQuestionsAreAnsweredInOrderAndNoneIsLost() async {
        held = ["one", "two"]
        a.ask("one", speak: true)
        await until("one asked") { asked == ["one"] }
        a.ask("two")
        let siri = Task { await self.a.answer("three", speak: false) }
        await pause()
        XCTAssertEqual(asked, ["one"], "one at a time")
        held = []
        await until("one spoken") { said == ["Answer to one."] }
        await pause()
        XCTAssertEqual(asked, ["one"], "two waits until one has been said")
        endSpeech()
        let third = await siri.value
        XCTAssertEqual(third, "Answer to three.")
        XCTAssertEqual(asked, ["one", "two", "three"])
        XCTAssertEqual(shown.filter { $0.hasPrefix("Answer") }, ["Answer to one.", "Answer to two.", "Answer to three."])
    }

    func testAQuestionWhileHeSpeaksIsAnsweredAtOnce() async {
        a.ask("one", speak: true)
        await until("one spoken") { said.count == 1 }
        a.ask("two")
        await until("two answered") { shown.contains("Answer to two.") }
        XCTAssertEqual(shown.filter { $0 == "Answer to one." }.count, 1)
    }

    func testWhenTheAIIsSlowHeSaysSoOnceAndTheAnswerWaitsForThat() async {
        a.patience = 0.05
        held = ["one"]
        a.ask("one", speak: true)
        await until("he says so") { said == ["One moment, master."] }
        held = []
        await until("answered") { shown.contains("Answer to one.") }
        await pause()
        XCTAssertEqual(said.count, 1, "the answer must not cut him off")
        endSpeech()
        await until("the answer spoken") { said == ["One moment, master.", "Answer to one."] }
        endSpeech()
        held = ["two"]
        a.ask("two")
        await pause()
        XCTAssertEqual(said.count, 2, "a typed question stays silent")
        a.cancelCurrent()
        a.ask("three", speak: true)
        await until("three spoken") { said.last == "Answer to three." }
        XCTAssertEqual(said.count, 3, "a quick answer needs no excuse")
    }

    func testAStopWhileHeAsksForAMomentEndsTheQuestion() async {
        a.patience = 0.05
        held = ["one"]
        a.ask("one", speak: true)
        await until("he says so") { said.count == 1 }
        a.cancelCurrent()
        held = []
        await pause()
        XCTAssertEqual(said, ["One moment, master."])
        XCTAssertFalse(shown.contains("Answer to one."))
    }

    func testAConversationGoesOnWithoutHisName() async {
        let was = (a.voice.musicPlays, a.voice.microphone)
        defer { (a.voice.musicPlays, a.voice.microphone) = was }
        (a.voice.musicPlays, a.voice.microphone) = ({ false }, false)   // only whether he wants to listen counts here
        func afterwards(_ words: String, typed: Bool = false) async -> Assistant.Phase {
            let before = said.count
            if typed { a.ask(words, speak: true) } else { a.voice.onCommand?(words) }
            await until("\(words) spoken") { said.count > before }
            endSpeech()
            await until("the end of \(words)") { a.phase != .speaking }
            let phase = a.phase
            a.cancelCurrent()
            return phase
        }
        var phase = await afterwards("tell me about otters")
        XCTAssertNotEqual(phase, .listening, "switched off in Settings")
        s.followUp = true
        phase = await afterwards("tell me about foxes")
        XCTAssertEqual(phase, .listening)
        phase = await afterwards("thanks")
        XCTAssertNotEqual(phase, .listening, "that ends it")
        phase = await afterwards("tell me about owls", typed: true)
        XCTAssertNotEqual(phase, .listening, "typed: nobody is talking")
        a.voice.musicPlays = { true }
        phase = await afterwards("tell me about bees")
        XCTAssertNotEqual(phase, .listening, "a song is no question")
    }

    func testASheetBelongsToOneQuestionAndTheNextWaits() async {
        a.think = { [weak self] text, _, _ in
            guard let self else { throw CancellationError() }
            self.asked.append(text)
            let ok = await self.a.requestConsent(title: "\(text)?", message: "Test")
            return AgentOutcome(text: "\(text) \(ok ? "yes" : "no").", actions: [])
        }
        a.ask("one")
        a.ask("two")
        await until("first sheet") { a.consentPrompt?.title == "one?" }
        await pause()
        XCTAssertEqual(asked, ["one"])
        let first = a.consentPrompt!.id
        a.resolveConsent(true, requestID: first)
        await until("second sheet") { a.consentPrompt?.title == "two?" }
        a.resolveConsent(true, requestID: first)   // a late tap on the first
        XCTAssertEqual(a.consentPrompt?.title, "two?")
        a.resolveConsent(false, requestID: a.consentPrompt?.id)
        await until("both answered") { shown.contains("two no.") }
        XCTAssertTrue(shown.contains("one yes."))
    }

    func testATasksSheetWaitsForTheQuestionAtWork() async {
        held = ["one"]
        a.ask("one")
        await until("asked") { asked == ["one"] }
        var draft = PendingAction(url: URL(string: "alfred-test-nothing://x")!, label: "the test link opens")
        draft.origin = .ownerOnly
        XCTAssertTrue(a.keepDraft(draft))
        a.voiceSettled()
        await pause()
        XCTAssertNil(a.consentPrompt)
        held = []
        await until("the task's sheet") { a.consentPrompt != nil }
        XCTAssertTrue(shown.contains("Answer to one."))
    }

    // MARK: doubles

    private func remember(_ fact: String, id: String) -> ToolCall { ToolCall(id: id, name: "remember", args: ["fact": fact]) }

    func testTheSameCallTwiceInOneRequestRunsOnce() async throws {
        var step = 0, seen = ""
        let out = try await Agent.run("remember that I like tea", useHistory: false, session: ToolSession(),
                                      route: [ModelChoice.Stop(service: .gemini, models: ["g"])], model: { c in
            step += 1
            if step == 1 { return LLMReply(text: "", calls: [self.remember("I like tea", id: "1"), self.remember(" I like tea ", id: "2")]) }
            seen = "\(c.msgs)"
            return LLMReply(text: "Done.", calls: [])
        })
        XCTAssertEqual(out.text, "Done.")
        XCTAssertEqual(store.facts.map(\.text), ["I like tea"])
        XCTAssertTrue(seen.contains("not run again"), seen)
        XCTAssertFalse(seen.contains("one change in this request"), "a double is no refusal")
    }

    func testADeclinedCallIsNotAskedAgain() async {
        s.approvalMode = "always"
        let env = ToolEnv(userText: "copy hello")
        let first = Task { await Tools.run("copy_to_clipboard", ["text": "hello"], env: env) }
        await until("sheet") { a.consentPrompt != nil }
        a.resolveConsent(false)
        let refused = await first.value
        let second = Task { await Tools.run("copy_to_clipboard", ["text": "hello"], env: env) }
        await pause()
        XCTAssertNil(a.consentPrompt)
        a.resolveConsent(false)
        let again = await second.value
        XCTAssertEqual(again, refused)
        XCTAssertEqual(env.failureCode, "consent_denied")
    }

    func testTheOwnerMayAskForTheSameTwice() {
        // Two requests, two records.
        let first = ToolSession(), second = ToolSession()
        first.acts.begin("set_timer")
        XCTAssertTrue(first.acts.said.contains("still under way"))
        first.acts.end("set_timer", ["minutes": 5], result: "Set.", code: nil, acted: true, queued: false)
        XCTAssertNotNil(first.acts.earlier("set_timer", ["minutes": 5]))
        XCTAssertNil(first.acts.earlier("set_timer", ["minutes": 6]))
        XCTAssertNil(second.acts.earlier("set_timer", ["minutes": 5]))
        first.acts.begin("set_alarm")
        first.acts.end("set_alarm", ["time": "7"], result: "No.", code: "no_access", acted: true, queued: false)
        XCTAssertNil(first.acts.earlier("set_alarm", ["time": "7"]), "what failed may be tried again")
        first.acts.end("list_events", [:], result: "x", code: nil, acted: true, queued: false)
        XCTAssertNil(first.acts.earlier("list_events", [:]))
        XCTAssertEqual(first.acts.said, "Before I was stopped I had set the timer, master.")
        // Only made ready, or nothing to do: not called done.
        second.acts.end("call", ["number": "1"], result: "Queued.", code: nil, acted: false, queued: true)
        second.acts.end("stop_sharing", [:], result: "Already off.", code: nil, acted: false, queued: false)
        XCTAssertNotNil(second.acts.earlier("call", ["number": "1"]))
        XCTAssertNil(second.acts.earlier("stop_sharing", [:]))
        XCTAssertTrue(second.acts.isEmpty)
    }

    // MARK: stopping

    func testEveryWayOfStoppingEndsTheWorkAndTheNextQuestionWorks() async {
        let ways: [(String, () -> Void)] = [
            ("Stop button", { self.a.cancelCurrent() }),
            ("stop", { self.a.ask("Alfred, stop.") }),
            ("that's enough", { self.a.ask("That\u{2019}s enough, Alfred") }),
            ("Siri", { Task { _ = await self.a.answer("stop", speak: false) } }),
            ("Talk", { self.a.listenNow(greet: false) }),
            ("a call", { NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]) }),
            ("headphones", { NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [
                AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]) })
        ]
        for (what, stop) in ways {
            // While he thinks, with another question waiting.
            (asked, lines, held) = ([], [], ["one"])
            a.log = []
            a.ask("one", speak: true)
            a.ask("two", speak: true)
            await until("\(what): asked") { asked == ["one"] }
            stop()
            await until("\(what): line empty") { a.line.isIdle }
            XCTAssertNotEqual(a.phase, .thinking, what)
            // "one" would still answer now if it hadn't been cancelled.
            held = []
            await pause()
            XCTAssertEqual(asked, ["one"], what)
            XCTAssertFalse(shown.contains { $0.hasPrefix("Answer") }, what)
            XCTAssertEqual(said, [], what)
            XCTAssertTrue(shown.contains { $0.contains("2 questions were not answered") }, "\(what): \(shown)")

            // While he speaks.
            a.ask("three", speak: true)
            await until("\(what): spoken") { said == ["Answer to three."] }
            XCTAssertEqual(a.voice.mode, .speaking, what)
            stop()
            await until("\(what): silent") { a.voice.mode != .speaking }
            await pause()
            XCTAssertEqual(said, ["Answer to three."], "\(what): nothing more is said")
            XCTAssertNotEqual(a.phase, .speaking, what)
        }
    }

    func testOnlyAWholeSentenceMeansStop() async {
        for words in ["don't stop", "please don't stop", "when does the bus stop", "stop the pasta timer", "that's enough for ten people"] {
            XCTAssertFalse(Assistant.meansStop(Assistant.nameless(words), atWork: true), words)
        }
        held = ["one"]
        a.ask("one")
        await until("asked") { asked == ["one"] }
        a.ask("don't stop")
        await pause()
        XCTAssertFalse(a.line.isIdle)
        held = []
        await until("both answered") { shown.contains("Answer to don't stop.") }
        XCTAssertTrue(shown.contains("Answer to one."))
        // Said by himself it does nothing: his own words never come back as the owner's.
        a.ask("one", speak: true)
        await until("spoken") { said.count == 1 }
        XCTAssertEqual(a.voice.mode, .speaking)
        XCTAssertEqual(a.voice.heard, "")
    }

    func testOtherAudioChangesDoNotStopHim() async {
        held = ["one"]
        a.ask("one")
        await until("asked") { asked == ["one"] }
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [
            AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue])
        await pause()
        XCTAssertFalse(a.line.isIdle)
    }

    func testAfterACallHeDoesNotSpeakByHimself() async {
        // A sheet stays for a tap; the answer after it is shown, not spoken.
        a.think = { [weak self] text, _, _ in
            let ok = await self?.a.requestConsent(title: "Read?", message: "Test") ?? false
            return AgentOutcome(text: "Read: \(ok).", actions: [])
        }
        a.ask("one", speak: true)
        await until("sheet") { a.consentPrompt != nil }
        a.cutShort()
        XCTAssertNotNil(a.consentPrompt)
        a.voice.restartEngine()   // as one second after the call
        a.resolveConsent(true, requestID: a.consentPrompt?.id)
        await until("answered") { shown.contains("Read: true.") }
        await pause()
        XCTAssertEqual(said, [])
        // The agenda that was waiting isn't read out when the call ends.
        held = ["two"]
        a.think = { [weak self] text, _, _ in try await self?.slow(text) ?? AgentOutcome(text: "", actions: []) }
        a.ask("two")
        a.handleNotification(["action": "arrival_brief"])
        a.cutShort()
        a.voice.restartEngine()
        await pause()
        XCTAssertEqual(said, [])
        XCTAssertNotEqual(a.phase, .thinking)
    }

    func testStopWithAnActionsSheetUpSaysNothingAndOpensNothing() async {
        var action = PendingAction(url: URL(string: "alfred-test-nothing://x")!, label: "the test link opens")
        action.origin = .ownerOnly
        a.perform(action)
        await until("sheet") { a.consentPrompt != nil }
        a.cancelCurrent()
        await pause()
        XCTAssertNil(a.consentPrompt)
        XCTAssertNil(a.pendingAction)
        XCTAssertEqual(said, [])
        XCTAssertFalse(shown.contains(ActionGate.declined))
    }

    /// iOS lost the sound: no word ever comes that the speech has ended.
    func testSpeechWhoseEndIsNeverReportedHoldsUpNothing() async {
        a.voice.longest = { _ in 0.3 }
        defer { a.voice.longest = VoiceEngine.usualLongest }
        a.ask("one", speak: true)
        a.ask("two", speak: true)
        await until("the second one spoken") { said == ["Answer to one.", "Answer to two."] }
        await until("done") { a.voice.mode != .speaking && a.line.isIdle }
        XCTAssertNotEqual(a.phase, .thinking)
        XCTAssertGreaterThan(VoiceEngine.usualLongest(String(repeating: "a", count: 600)), 120, "a long briefing is not cut off")
    }

    /// The screen going dark in the middle of a briefing is no "stop".
    func testLeavingAlfredEndsNothing() async {
        held = ["one"]
        a.ask("one", speak: true)
        a.ask("two", speak: true)
        await until("asked") { asked == ["one"] }
        a.appEnteredBackground()
        held = []
        await until("the first one spoken") { said == ["Answer to one."] }
        a.appEnteredBackground()   // in the middle of a sentence
        XCTAssertEqual(a.voice.mode, .speaking)
        endSpeech()
        await until("the second one spoken") { said == ["Answer to one.", "Answer to two."] }
        XCTAssertFalse(shown.contains { $0.contains("not answered") })
    }

    func testOpeningAnotherAppHimselfDoesNotEndTheNextQuestion() async {
        held = ["one"]
        a.ask("one", speak: true)
        await until("asked") { asked == ["one"] }
        var action = PendingAction(url: URL(string: "alfred-test-nothing://x")!, label: "the test link opens")
        action.preapproved = true
        a.perform(action)
        a.appEnteredBackground()
        held = []
        await until("answered") { shown.contains("Answer to one.") }
        await pause()
        XCTAssertEqual(said, [], "in another app he answers in writing")
    }

    func testWhatWasDoneBeforeAStopIsSaidWhenAsked() async {
        var step = 0
        a.think = { text, image, session in
            try await Agent.run(text, image: image, session: session, route: [ModelChoice.Stop(service: .gemini, models: ["g"])], model: { _ in
                step += 1
                if step == 1 { return LLMReply(text: "", calls: [self.remember("I like tea", id: "1")]) }
                try await Task.sleep(nanoseconds: 20_000_000_000)
                return LLMReply(text: "Late.", calls: [])
            })
        }
        a.ask("remember that I like tea and tell me a story", speak: true)
        await until("second step") { step == 2 }
        a.ask("stop")
        let told = await a.answer("What did you do, Alfred?", speak: false)
        XCTAssertEqual(told, "Before I was stopped I had saved the memory, master.")
        XCTAssertEqual(store.facts.count, 1)
        await until("kept for the AI") { !store.turns.isEmpty }
        XCTAssertEqual(store.turns.map(\.a), [told])
        XCTAssertEqual(said, [])
    }

    func testNothingDoneIsSaidToo() async {
        held = ["one"]
        a.ask("one")
        await until("asked") { asked == ["one"] }
        a.cancelCurrent()
        let told = await a.answer("what have you done", speak: false)
        XCTAssertEqual(told, "I had changed nothing yet, master.")
        XCTAssertTrue(store.turns.isEmpty)
        XCTAssertEqual(a.log.filter { $0.text == told }.count, 1)
    }

    /// Stop reaches the network request, the count of today's questions, the small local AI and the offline part.
    func testStopReachesTheRequestItself() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("turn-order-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let usage = UsageToday(file: file), kept = KeptQuestions.shared
        XCTAssertTrue(kept.add("hello there"))
        defer { kept.remove(Set(kept.items.filter { $0.text == "hello there" }.map(\.id))) }
        for kind in [ModelChoice.Kind.everyday, .local] {
            var services: [Provider] = [], cancelled = false, ended = false
            let first: Provider = kind == .local ? .custom : .gemini
            a.think = { text, image, session in
                defer { ended = true }
                return try await Agent.run(text, image: image, session: session, route: [
                    ModelChoice.Stop(service: first, models: ["m"], kind: kind), ModelChoice.Stop(service: .openai, models: ["o"], kind: .fallback)
                ], model: { c in
                    services.append(c.stop.service)
                    _ = try await usage.counted(c.stop.service, "m") {
                        do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { cancelled = true; throw error }
                        return (200, Data())
                    }
                    return LLMReply(text: "Late.", calls: [])
                })
            }
            let rested = LocalBrain.rests
            a.ask("hello there", speak: true)
            await until("\(kind) sent") { services == [first] }
            a.cancelCurrent()
            await until("\(kind) request cancelled") { cancelled && ended }
            await pause()
            XCTAssertEqual(services, [first], "\(kind): nobody else is asked")
            XCTAssertEqual(usage.queue(first, ["m"], from: 0, chosen: "", asks: { _ in true }), [0], "\(kind): a stop is no failure")
            XCTAssertEqual(LocalBrain.rests, rested)
            XCTAssertEqual(said, [])
        }
        // An answer that came just as he was stopped counts for nothing, and the offline part doesn't take over.
        for end in [JarvisError(message: "No internet.", out: true) as Error?, nil] {
            a.log = []
            held = ["hello there"]
            var ended = false
            a.think = { _, _, _ in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                ended = true
                if let end { throw end }
                return AgentOutcome(text: "Late.", actions: [], service: .gemini)
            }
            a.ask("hello there", speak: true)
            await pause()
            a.cancelCurrent()
            await until("ended") { ended }
            await pause()
            XCTAssertEqual(shown, ["hello there", "Stopped."])
            XCTAssertTrue(store.turns.isEmpty)
            XCTAssertTrue(kept.items.contains { $0.text == "hello there" }, "not answered, so still kept")
        }
    }
    // MARK: found by the checkers

    private var routeGone: Notification.Name { AVAudioSession.routeChangeNotification }
    private func pullHeadphones() {
        NotificationCenter.default.post(name: routeGone, object: nil, userInfo: [
            AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
    }
    private var draft: PendingAction {
        var d = PendingAction(url: URL(string: "alfred-test-nothing://x")!, label: "the test link opens")
        d.origin = .ownerOnly
        return d
    }

    func testStopByVoiceOverASheetEndsTheWaitingQuestions() async {
        a.think = { [weak self] text, _, _ in
            self?.asked.append(text)
            if text == "one" { _ = await self?.a.requestConsent(title: "one?", message: "Test") }
            return AgentOutcome(text: "Answer to \(text).", actions: [], service: .gemini)
        }
        for words in ["stop", "that's enough"] {
            (asked, lines) = ([], [])
            a.ask("one", speak: true)
            a.ask("two", speak: true)
            await until("\(words): sheet") { a.consentPrompt != nil }
            a.voice.onCommand?(words)
            await pause()
            XCTAssertNil(a.consentPrompt, words)
            XCTAssertTrue(a.line.isIdle, words)
            XCTAssertEqual(asked, ["one"], words)
            XCTAssertEqual(said, [], words)
        }
    }

    func testWhatWaitedRunsAfterASiriQuestion() async {
        s.approvalMode = "always"
        for what in ["a task's action", "the agenda"] {
            a.cancelCurrent()
            (asked, held) = ([], ["one"])
            let siri = Task { await self.a.answer("one", speak: false) }
            await until("\(what): asked") { asked == ["one"] }
            if what == "the agenda" { a.handleNotification(["action": "arrival_brief"]) } else { XCTAssertTrue(a.keepDraft(draft)) }
            await pause()
            XCTAssertNil(a.consentPrompt, "\(what) waits for the question")
            held = []
            _ = await siri.value
            await until("\(what): its sheet") { a.consentPrompt != nil }
        }
    }

    func testAQueuedSiriQuestionDoesNotLeaveHimThinking() async {
        held = ["one"]
        a.ask("one")
        await until("asked") { asked == ["one"] }
        let siri = Task { await self.a.answer("two", speak: false) }
        await pause()
        held = []
        _ = await siri.value
        await pause()
        XCTAssertFalse(a.phase.tapStops, "\(a.phase)")
    }

    func testACallWhileATasksSheetIsUpEndsTheQuestions() async {
        held = ["one"]
        a.ask("one", speak: true)
        a.ask("two", speak: true)
        await until("asked") { asked == ["one"] }
        let job = Task { await self.a.requestConsent(title: "Job read?", message: "Test") }
        await until("sheet") { a.consentPrompt != nil }
        a.cutShort()
        await pause()
        XCTAssertTrue(a.line.isIdle)
        XCTAssertEqual(a.consentPrompt?.title, "Job read?")
        a.resolveConsent(true, requestID: a.consentPrompt?.id)
        let allowed = await job.value
        XCTAssertTrue(allowed)
        XCTAssertFalse(a.phase.tapStops, "\(a.phase)")
        XCTAssertEqual(said, [])
    }

    func testWhatDidYouDoIsNotAboutAnOlderStop() async {
        held = ["one"]
        a.ask("one")
        await until("asked") { asked == ["one"] }
        a.cancelCurrent()
        held = []
        OfflineBrain.shared.offline = { true }
        _ = await a.answer("flip a coin", speak: false)
        OfflineBrain.shared.offline = { false }
        _ = await a.answer("what did you do", speak: false)
        XCTAssertEqual(asked, ["one", "what did you do"], "the old record is gone")
    }

    func testHeadphonesOutDoNotTurnTheMicrophoneBackOn() async {
        // As after Talk with "always listen" off.
        (a.voice.isRunning, a.voice.problem) = (true, "")
        pullHeadphones()
        await pause()
        XCTAssertFalse(a.voice.isRunning)
        XCTAssertEqual(a.voice.problem, "", "no new start was tried")
        XCTAssertEqual(a.phase, .sleeping)
    }
}
