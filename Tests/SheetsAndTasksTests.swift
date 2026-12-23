import AVFoundation
import XCTest
@testable import Jarvis

/// Where sheets, background tasks, Stop and erasing meet, with a slow stand-in for the AI and one for speech.
@MainActor final class SheetsAndTasksTests: XCTestCase {
    private let a = Assistant.shared, s = Settings.shared, store = MemoryStore.shared
    private var putBack: (() -> Void)?
    private var asked: [String] = []
    private var held: Set<String> = []
    private var lines: [AVSpeechUtterance] = []
    private var said: [String] { lines.map(\.speechString) }
    private var shown: [String] { a.log.map(\.text) }

    override func setUp() async throws {
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "the app must be on the screen")
        let was = (s.alwaysListen, s.followUp, s.voiceEngine, s.approvalMode, s.screenMode, s.shareContextWithAI), names = (s.callMe, s.homeCity)
        let turns = store.turns, facts = store.facts, diary = store.diary, offline = OfflineBrain.shared.offline, writing = ActionLogStore.shared.writing
        putBack = { [a, s, store] in
            a.voice.speaker = nil
            a.think = { try await Agent.run($0, image: $1, session: $2) }
            (s.alwaysListen, s.followUp, s.voiceEngine, s.approvalMode, s.screenMode, s.shareContextWithAI) = was
            (s.callMe, s.homeCity) = names
            OfflineBrain.shared.offline = offline
            ActionLogStore.shared.writing = writing
            Files.write("history.json", turns)
            Files.write("memory.json", MemoryFile(facts: facts, diary: diary))
            store.reload()
            (a.log, a.jobs) = ([], [])
        }
        (s.alwaysListen, s.followUp, s.voiceEngine, s.approvalMode, s.screenMode) = (false, false, "system", "smart", "auto")
        ActionLogStore.shared.writing = [.atomic]
        store.clearHistory()
        store.clearAll()
        OfflineBrain.shared.offline = { false }
        _ = OfflineBrain.shared.answerOffer("")
        a.voice.speaker = { [weak self] in self?.lines.append($0) }
        a.think = { [weak self] text, _, _ in
            self?.asked.append(text)
            while self?.held.contains(text) == true { try await Task.sleep(nanoseconds: 5_000_000) }
            return AgentOutcome(text: "Answer to \(text).", actions: [], service: .gemini)
        }
        await quietDown()
    }

    override func tearDown() async throws {
        guard let putBack else { return }
        await quietDown()
        putBack()
    }

    private func quietDown() async {
        for job in a.jobs { a.cancelJob(job.id) }
        (a.pilotOpen, a.otherSheetOpen, a.problemNoteOpen) = (false, false, false)
        a.cancelCurrent()
        a.voice.stop()
        await pause()
        (a.log, a.jobs) = ([], [])
    }

    @discardableResult
    private func until(_ what: String, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<300 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "never: \(what)")
        return condition()
    }
    private func pause() async { try? await Task.sleep(nanoseconds: 200_000_000) }
    private func endSpeech() { if let u = lines.last { a.voice.speechSynthesizer(AVSpeechSynthesizer(), didFinish: u) } }
    private func no() { a.resolveConsent(false, requestID: a.consentPrompt?.id) }

    /// A background task's step that asks first, and what came of it.
    private final class Step { var out: String?; var task: Task<Void, Never>? }
    private func step(background: Bool = true, _ tool: String = "list_reminders", _ args: [String: Any] = [:]) -> Step {
        let env = ToolEnv(userText: "Rex"), step = Step()
        env.session.background = background
        step.task = Task { step.out = await Tools.run(tool, args, env: env) }
        return step
    }
    /// A sheet nobody in the line asked for.
    private func sheet() async {
        Task { _ = await a.requestConsent(title: "Job?", message: "Test") }
        await until("sheet") { a.consentPrompt?.title == "Job?" }
    }
    private var draft: PendingAction {
        PendingAction(url: URL(string: "alfred-test-nothing://x")!, label: "the test link opens", origin: .ownerOnly)
    }

    // MARK: a task waits its turn

    func testATasksSheetWaitsUntilTheOwnerHasTalkedAndIsAnswered() async {
        a.voice.isRunning = true
        a.voice.listenForCommand(timeout: 60)
        XCTAssertEqual(a.voice.mode, .command)
        let job = step()
        await pause()
        XCTAssertNil(a.consentPrompt, "he is still talking")
        a.voice.hush()   // as when his sentence ends
        a.voice.onCommand?("one")
        await until("answered") { said.last == "Answer to one." }
        XCTAssertEqual(asked, ["one"])
        await pause()
        XCTAssertNil(a.consentPrompt, "he is still being answered")
        endSpeech()
        await until("the task's sheet") { a.consentPrompt != nil }
        no()
        await until("the task goes on") { job.out != nil }
        XCTAssertFalse(a.phase.tapStops, "\(a.phase)")
    }

    func testAWaitingTaskEndsWhenItIsCancelled() async {
        held = ["one"]
        a.ask("one")
        await until("asked") { asked == ["one"] }
        let job = step()
        await pause()
        XCTAssertNil(job.out)
        job.task?.cancel()
        await until("the task ends") { job.out != nil }
        held = []
        await until("answered") { shown.contains("Answer to one.") }
        await pause()
        XCTAssertNil(a.consentPrompt)
    }

    /// One task's sheet comes up while another task's tool is at work, which ends first. Nobody would end "executing" again.
    func testNoPhaseIsLeftBehindWhenTwoTasksOverlap() async {
        for yes in [false, true] {
            a.phase = .sleeping
            a.beginAction()
            Task { _ = await a.requestConsent(title: "Job?", message: "Test", phase: .approving); if yes { a.beginAction(); a.endAction(.executing) } }
            await until("sheet") { a.consentPrompt != nil }
            a.endAction(.sleeping)
            a.resolveConsent(yes, requestID: a.consentPrompt?.id)
            await pause()
            XCTAssertEqual(a.phase, .sleeping, "\(yes)")
        }
        // The other way round: the second ends while the first is still at work.
        a.beginAction()
        a.beginAction()
        a.endAction(.executing)
        XCTAssertEqual(a.phase, .executing)
        a.endAction(.sleeping)
        XCTAssertEqual(a.phase, .sleeping)
    }

    /// A turn ended under the sheet, and he already speaks again when it closes: nothing opens over his voice.
    func testALateEndDoesNotDisturbWhatHeSaysNext() async {
        a.ask("one", speak: true)
        await until("spoken") { said == ["Answer to one."] }
        await sheet()
        endSpeech()
        await pause()
        a.voice.speak("Good evening.")
        a.pendingAction = draft
        no()
        await pause()
        XCTAssertNotNil(a.pendingAction)
        XCTAssertEqual(a.voice.mode, .speaking)
        a.pendingAction = nil
        endSpeech()
    }

    func testTwoTasksAskOneAfterTheOther() async {
        a.phase = .executing   // a step of the task's own, such as a custom agent, must not keep it waiting
        let first = step()
        await until("first sheet") { a.consentPrompt != nil }
        let id = a.consentPrompt?.id, second = step()
        await pause()
        XCTAssertNil(second.out, "waits, and is not refused")
        no()
        await until("second sheet") { a.consentPrompt != nil && a.consentPrompt?.id != id }
        no()
        await until("both end") { first.out != nil && second.out != nil }
        XCTAssertEqual(first.out, second.out)
    }

    // MARK: a turn that ends under a sheet

    func testATurnThatEndsUnderASheetIsClosedWithIt() async {
        // Typed: the answer comes while the sheet is up.
        held = ["one"]
        a.ask("one")
        await until("asked") { asked == ["one"] }
        await sheet()
        held = []
        await until("answered") { shown.contains("Answer to one.") }
        no()
        await pause()
        XCTAssertFalse(a.phase.tapStops, "typed: \(a.phase)")

        // Spoken: the speech ends while the sheet is up.
        a.ask("two", speak: true)
        await until("spoken") { said.last == "Answer to two." }
        await sheet()
        endSpeech()
        await pause()
        XCTAssertEqual(a.voice.mode, .busy)
        no()
        await pause()
        XCTAssertFalse(a.phase.tapStops, "spoken: \(a.phase)")
        XCTAssertNotEqual(a.voice.mode, .busy, "his name is heard again")

        // A call ends the speech while the sheet is up.
        a.ask("three", speak: true)
        await until("spoken") { said.last == "Answer to three." }
        await sheet()
        a.cutShort()
        no()
        await pause()
        XCTAssertFalse(a.phase.tapStops, "a call: \(a.phase)")
    }

    func testWhatWasPreparedUnderASheetComesUpAfterIt() async {
        await sheet()
        XCTAssertTrue(a.keepDraft(draft))
        no()
        await until("the task's action") { a.consentPrompt?.title == "Approve this action?" }

        // A question through Siri that ends under a sheet.
        await quietDown()
        held = ["one"]
        let siri = Task { await a.answer("one", speak: false) }
        await until("asked") { asked == ["one"] }
        XCTAssertTrue(a.keepDraft(draft))
        await sheet()
        held = []
        _ = await siri.value
        no()
        await until("after Siri") { a.consentPrompt?.title == "Approve this action?" }
    }

    func testAnActionsOwnSheetIsFinishedBeforeTheNext() async {
        a.perform(draft)
        await until("sheet") { a.consentPrompt != nil }
        let id = a.consentPrompt?.id
        XCTAssertTrue(a.keepDraft(draft))
        no()
        await until("declined aloud") { said.last == ActionGate.declined }
        await pause()
        XCTAssertNil(a.consentPrompt, "not while he still speaks about the first")
        endSpeech()
        await until("the next one") { a.consentPrompt != nil && a.consentPrompt?.id != id }
    }

    func testASheetThatGoesAwayByItselfIsANo() async {
        var answer: Bool?
        Task { answer = await a.requestConsent(title: "Job?", message: "Test") }
        await until("sheet") { a.consentPrompt != nil }
        a.consentPrompt = nil
        await until("an answer") { answer != nil }
        XCTAssertEqual(answer, false)
        XCTAssertTrue(a.canShowPrompt)
    }

    func testNothingIsAskedBehindTheCameraThePhotosOrErase() async {
        s.approvalMode = "always"
        a.otherSheetOpen = true
        let own = step(background: false, "copy_to_clipboard", ["text": "Rex"]), job = step()
        a.perform(draft)
        await until("refused") { own.out != nil }
        XCTAssertTrue(own.out?.contains("something else is open") == true, own.out ?? "")
        await pause()
        XCTAssertNil(a.consentPrompt)
        XCTAssertNotNil(a.pendingAction)
        XCTAssertNil(job.out, "a task waits")
        a.otherSheetClosed()
        await until("the action") { a.consentPrompt?.title == "Approve this action?" }
        no()
        await until("declined aloud") { said.last == ActionGate.declined }
        endSpeech()
        await until("the task") { a.consentPrompt != nil }
        no()
        await until("the task goes on") { job.out != nil }
    }

    // MARK: stopping and erasing

    func testAStoppedTaskSaysNothingMore() async {
        a.startJob("hello")
        let job = a.jobs[0]
        a.cancelJob(job.id)
        await job.task?.value
        XCTAssertEqual(shown, [], "nothing finished")
        XCTAssertEqual(a.jobs.first?.status, "Cancelled.")
    }

    func testStopOnALockedIPhoneLeavesWhatTheOwnerHadWaiting() async {
        let second = PendingAction(url: URL(string: "alfred-test-nothing://second")!, label: "the second link opens", origin: .ownerOnly)
        for locked in [true, false] {
            for (waiting, spoken) in [(draft, nil), (nil, draft), (draft, second)] as [(PendingAction?, PendingAction?)] {
                asked = []
                held = ["one"]
                a.ask("one")
                await until("asked") { asked == ["one"] }
                (a.pendingAction, a.speakingAction) = (waiting, spoken)
                DeviceLock.$assumed.withValue(locked) { a.ask("stop") }
                XCTAssertTrue(a.line.isIdle)
                XCTAssertNil(a.speakingAction)
                XCTAssertEqual(a.pendingAction?.url, locked ? draft.url : nil)
                a.pendingAction = nil
            }
        }
    }

    func testAQuestionStoppedByErasingSavesNothingAfterwards() async {
        var step = 0
        a.think = { text, image, session in
            try await Agent.run(text, image: image, session: session, route: [ModelChoice.Stop(service: .gemini, models: ["g"])], model: { _ in
                step += 1
                if step == 1 { return LLMReply(text: "", calls: [ToolCall(id: "1", name: "remember", args: ["fact": "I like walrus tea"])]) }
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return LLMReply(text: "Late.", calls: [])
            })
        }
        a.ask("remember that I like walrus tea and tell me a story")
        await until("second step") { step == 2 }
        XCTAssertEqual(store.facts.count, 1)
        let done = await Forgetting.erase(keys: false, confirm: { true })
        XCTAssertEqual(done, "It is all erased, master.")
        await pause()
        XCTAssertTrue(store.turns.isEmpty && store.facts.isEmpty)
        let file = try? String(contentsOf: Files.root.appendingPathComponent("history.json"), encoding: .utf8)
        XCTAssertFalse(file?.contains("walrus") == true)
        XCTAssertEqual(shown, [])
    }

    func testOldChatsAreNotSummedUpWhileLocked() async {
        s.shareContextWithAI = false   // then nothing is sent, and the summary is made here
        let old = (0..<41).map { Turn(u: "question \($0)", a: "Noted.", date: Date(timeIntervalSinceNow: -90_000), service: "gemini") }
        Files.write("history.json", old)
        store.reload()
        _ = await DeviceLock.$assumed.withValue(true) { await a.answer("one", speak: false) }
        XCTAssertEqual(asked, ["one"])
        XCTAssertEqual(store.turns.count, 42)
        XCTAssertTrue(store.diary.isEmpty)
        _ = await DeviceLock.$assumed.withValue(false) { await a.answer("two", speak: false) }
        XCTAssertEqual(store.diary.count, 1, "at the next question asked unlocked")
    }
}
