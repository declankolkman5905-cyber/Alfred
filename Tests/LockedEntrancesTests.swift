import UIKit
import XCTest
@testable import Jarvis

/// Every way in, on a locked iPhone: nothing private is said or sent, and nothing is done that isn't on the short list.
@MainActor final class LockedEntrancesTests: XCTestCase {
    private let a = Assistant.shared, store = MemoryStore.shared, s = Settings.shared
    private var putBack: [() -> Void] = []

    override func setUp() async throws {
        let facts = store.facts, mode = s.approvalMode, share = s.shareContextWithAI, screen = s.screenMode, helpers = s.helpers
        let kept = KeptQuestions.shared.items
        let offline = OfflineBrain.shared.offline, log = a.log, day = UserDefaults.standard.string(forKey: "lastBriefing")
        putBack = [{ [a, store, s] in
            a.voice.stop()
            (a.pendingAction, a.pendingPhoto, a.log) = (nil, nil, log)
            store.facts = facts
            store.clearHistory()
            (s.approvalMode, s.shareContextWithAI, s.screenMode, s.helpers) = (mode, share, screen, helpers)
            OfflineBrain.shared.offline = offline
            KeptQuestions.shared.remove(Set(KeptQuestions.shared.items.map(\.id)))
            kept.forEach { _ = KeptQuestions.shared.add($0.text) }
            UserDefaults.standard.set(day, forKey: "lastBriefing")
        }]
        a.cancelCurrent()   // in the simulator a question of an earlier test may still be spoken
        a.voice.stop()
        (a.pendingAction, a.pendingPhoto, a.log) = (nil, nil, [])
        store.facts = [Fact(text: "The hint is Rex", date: Date())]
        store.clearHistory()
        store.addTurn("Who is my dentist?", "Doctor Rex", outside: false, service: s.provider, isPrivate: true, memories: true)
        (s.approvalMode, s.shareContextWithAI, s.screenMode) = ("smart", true, "auto")
        OfflineBrain.shared.offline = { true }
        KeptQuestions.shared.remove(Set(KeptQuestions.shared.items.map(\.id)))
        for timer in OfflineTimers.running() { await OfflineTimers.cancel(timer) }
    }

    override func tearDown() async throws {
        putBack.forEach { $0() }
        for timer in OfflineTimers.running() { await OfflineTimers.cancel(timer) }
    }

    private func locked<T>(_ body: () async throws -> T) async rethrows -> T { try await DeviceLock.$assumed.withValue(true, operation: body) }
    private func action(_ preapproved: Bool) -> PendingAction {
        PendingAction(url: URL(string: "sms:5550100&body=Rex")!, label: "Messages opens with the text to Rex", preview: "Rex",
                      origin: .ownerOnly, tool: "send_message", preapproved: preapproved)
    }

    // MARK: the rule all entrances share

    func testOnlyAShortListRunsWhileLocked() {
        let open: Set = ["set_timer", "set_alarm", "create_reminder", "flashlight", "stop_sharing",
                         "get_weather", "device_status", "web_search", "get_news", "read_webpage"]
        for tool in Tools.specs.map(\.name) + ["agent_file", "a_new_tool"] where !open.contains(tool) {
            XCTAssertNotEqual(ConsentPolicy.decide(tool, OriginFacts(screenMentioned: true, clipboardMentioned: true, locked: true, sharingOff: true), mode: "smart"), .run, tool)
        }
        for tool in open { XCTAssertEqual(ConsentPolicy.decide(tool, OriginFacts(locked: true), mode: "smart"), .run, tool) }
    }

    func testNothingSavedIsReadOrChangedWhileLocked() async {
        let notes = store.notes()
        for (tool, args) in [("save_note", ["text": "Rex"]), ("search_memory", ["query": "hint"]), ("find_contact", ["name": "Rex"]),
                             ("list_events", [:]), ("list_reminders", [:]), ("create_event", ["title": "Rex", "start": "2030-01-01T10:00"]),
                             ("complete_reminder", ["find": "Rex"]), ("delete_event", ["find": "Rex"]), ("deep_research", ["question": "Rex"]),
                             ("copy_to_clipboard", ["text": "Rex"]), ("read_clipboard", [:]), ("list_agents", [:]),
                             ("run_agent", ["name": "Rex", "task": "Rex"])] as [(String, [String: Any])] {
            let env = ToolEnv(userText: "Rex")
            env.session.locked = true
            let said = await Tools.run(tool, args, env: env)
            XCTAssertTrue(said.contains(DeviceLock.line), "\(tool): \(said)")
            XCTAssertFalse(said.contains("Rex"), tool)
        }
        XCTAssertEqual(store.notes(), notes)
    }

    // MARK: the main screen

    func testAnActionWaitsForTheUnlockedIPhone() async {
        await locked {
            a.perform(action(true))
            XCTAssertNotNil(a.pendingAction, "not opened, not lost")
            XCTAssertFalse(a.canShowPrompt)
            XCTAssertFalse(a.runWaiting())
            let allowed = await a.requestConsent(title: "Rex?", message: "Rex")
            XCTAssertFalse(allowed)
        }
        XCTAssertNotNil(a.pendingAction)
        XCTAssertTrue(a.canShowPrompt)
    }

    // MARK: his name, and the photo button

    func testHisNameOnALockedIPhoneTellsNothingAndDropsThePhoto() async {
        a.pendingPhoto = UIImage()
        await locked {
            a.voice.onCommand?("what do you remember about me")
            for _ in 0..<100 where a.log.count < 3 { try? await Task.sleep(nanoseconds: 20_000_000) }
        }
        XCTAssertEqual(a.log.count, 3)
        XCTAssertTrue(a.log.last?.text.contains(DeviceLock.line) == true, a.log.last?.text ?? "")
        XCTAssertFalse(a.log.contains { $0.text.contains("Rex") })
        XCTAssertNil(a.pendingPhoto, "not kept for a later, unrelated question")
        XCTAssertTrue(a.log.contains { $0.text.contains("left your photo out") })
    }

    // MARK: Siri, Shortcuts and the Action button

    func testSiriTellsNothingWhileLocked() async throws {
        try await locked {
            for words in ["what do you remember about me", "what's on today", "read my reminders", "call Rex", "repeat that", "cancel the timer"] {
                let intent = AskJarvisIntent()
                intent.request = words
                let said = try await intent.perform().value ?? ""
                XCTAssertTrue(said.contains(DeviceLock.line), "\(words): \(said)")
            }
        }
        XCTAssertNil(a.pendingAction)
        XCTAssertTrue(TalkToJarvisIntent.openAppWhenRun, "iOS asks to unlock before it opens an app")
    }

    func testALockedRequestTakesNothingPrivateToTheAI() async throws {
        s.helpers = [Helper(name: "Call Rex", about: "rings Rex")]
        var sent = ""
        let route = [ModelChoice.Stop(service: s.provider, models: ["m"])]
        let out = try await locked {
            try await Agent.run("look at my screen", session: ToolSession(), route: route, model: { c in
                sent = c.system + "\(c.msgs)"
                return LLMReply(text: "No.", calls: [])
            })
        }
        XCTAssertFalse(sent.contains("Rex"))
        XCTAssertTrue(sent.contains(DeviceLock.line), "no picture, and he says why")
        XCTAssertTrue(out.carriesOthersWords, "a stranger may have asked")
    }

    // MARK: notifications, the morning briefing and the arrival brief

    func testTheMorningBriefingWaits() {
        UserDefaults.standard.removeObject(forKey: "lastBriefing")
        DeviceLock.$assumed.withValue(true) { a.handleNotification(["briefing": "1", "brief": "morning"]) }
        XCTAssertEqual(a.log.map(\.text), [DeviceLock.line])
        XCTAssertNil(UserDefaults.standard.string(forKey: "lastBriefing"), "still to come today")
    }

    func testTheArrivalBriefWaits() async {
        await locked {
            a.handleNotification(["action": "arrival_brief"])
            for _ in 0..<100 where a.log.isEmpty { try? await Task.sleep(nanoseconds: 20_000_000) }
        }
        XCTAssertEqual(a.log.first?.text, "Unlock your iPhone and open Alfred for today's agenda, master.")
    }

    func testTheWaitingNoteNamesNobody() {
        for preapproved in [true, false] {
            let note = a.waitingNote(action(preapproved))
            for secret in ["Rex", "5550100"] { XCTAssertFalse((note.title + note.body).contains(secret)) }
        }
    }

    func testTheHeldBriefingComesUpAfterUnlock() {
        UserDefaults.standard.removeObject(forKey: "lastBriefing")
        DeviceLock.$assumed.withValue(true) { a.runBriefing() }
        DeviceLock.$assumed.withValue(false) { _ = a.runWaiting() }
        XCTAssertNotNil(UserDefaults.standard.string(forKey: "lastBriefing"))
        a.cancelCurrent()
    }

    // MARK: what a stranger's words must not do

    func testALockedTimerOrAlarmLeavesTheHelperShortcutAlone() async {
        s.helpers = [Helper(name: "Rex timer", about: "clock"), Helper(name: "Rex alarm", about: "clock")]
        let access = FirstStart.shared.access
        defer { FirstStart.shared.access = access }
        FirstStart.shared.access = PermissionAccess(hearing: { .granted }, askHearing: { $0(true) }, notices: { .granted }, askNotices: {})
        for (tool, args) in [("set_timer", ["minutes": 5]), ("set_alarm", ["time": "2030-01-01T10:00"])] as [(String, [String: Any])] {
            let env = ToolEnv(userText: "set it")
            env.session.locked = true
            let said = await Tools.run(tool, args, env: env)
            XCTAssertTrue(env.actions.isEmpty, "\(tool) would open at the next unlock")
            XCTAssertFalse(said.contains("Rex"), said)
        }
    }

    /// iOS can't show its question over a locked iPhone; waiting for the answer would hold up every later question.
    func testNoQuestionOfTheIPhonesIsWaitedForWhileLocked() async {
        let access = FirstStart.shared.access, status = CalendarService.status
        defer { FirstStart.shared.access = access; CalendarService.status = status }
        var asked = 0
        FirstStart.shared.access = PermissionAccess(hearing: { .granted }, askHearing: { $0(true) }, notices: { .notAsked }, askNotices: { asked += 1 })
        CalendarService.status = { _ in .notDetermined }
        s.helpers = []
        await locked {
            for (tool, args) in [("set_timer", ["minutes": 5]), ("set_alarm", ["time": "2030-01-01T10:00"]), ("create_reminder", ["title": "Tea"])] as [(String, [String: Any])] {
                let env = ToolEnv(userText: "do it")
                env.session.locked = true
                let said = await Tools.run(tool, args, env: env)
                XCTAssertTrue(said.contains(PhoneQuestion.later), "\(tool): \(said)")
            }
        }
        XCTAssertEqual(asked, 0)
        XCTAssertTrue(OfflineTimers.running().isEmpty)
    }

    func testYesWhileLockedKeepsNothing() async {
        let said = await locked {
            _ = await a.answer("who painted the night watch", speak: false)
            return await a.answer("yes", speak: false)
        }
        XCTAssertTrue(said.contains(DeviceLock.line), said)
        XCTAssertTrue(KeptQuestions.shared.items.isEmpty)
    }

    func testALockedRequestKeepsTheOwnersWaitingAction() async {
        let mine = action(true)
        await locked {
            a.perform(mine)
            for words in ["cancel", "stop", "forget it", "never mind"] { _ = await a.answer(words, speak: false) }
            XCTAssertEqual(a.pendingAction?.url, mine.url)
            a.perform(PendingAction(url: URL(string: "tel:5550199")!, label: "a stranger's call", preview: "x", origin: .ownerOnly, tool: "call", preapproved: false))
        }
        XCTAssertEqual(a.pendingAction?.url, mine.url)
    }

    // MARK: links and the widget

    func testALinkCanOnlyMakeHimListen() {
        for good in ["alfred://listen", "alfred://listen/"] { XCTAssertTrue(Assistant.asksToListen(URL(string: good)!), good) }
        for bad in ["alfred://listen?ask=memories", "alfred://listen/memories", "alfred://memories", "alfred://", "https://listen", "alfred:listen"] {
            XCTAssertFalse(Assistant.asksToListen(URL(string: bad)!), bad)
        }
    }

    // MARK: timers

    func testATimersNameStaysPrivate() async {
        _ = OfflineTimers.add(label: "Rex clinic", end: Date().addingTimeInterval(600))
        let said = await locked { await a.answer("how long is left on my timer", speak: false) }
        XCTAssertTrue(said.hasPrefix("Timer: "), said)
        XCTAssertFalse(said.contains("Rex"), said)
        let mine = await DeviceLock.$assumed.withValue(false) { await a.answer("how long is left on my timer", speak: false) }
        XCTAssertTrue(mine.contains("Rex clinic"), mine)
        XCTAssertEqual(TimerWords.lockScreen, "Timer")
    }
}
