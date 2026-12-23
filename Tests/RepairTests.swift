import XCTest
@testable import Jarvis

/// Repairs to backup, undo, routines, the offline part and a few sentences.
@MainActor final class RepairTests: XCTestCase {
    private let a = Assistant.shared
    private let r = Routines.shared
    private let mem = MemoryStore.shared
    private static let writer = Protect.writer
    private var was: (url: URL, writing: Data.WritingOptions, offline: () -> Bool, brain: () -> Bool, mode: String, log: [LogLine],
                      levels: Personality, manner: String, helpers: [Helper], turns: Data?, timers: Data?, logWriting: Data.WritingOptions)!
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repair-tests-\(UUID().uuidString)")
    private var history: URL { Files.root.appendingPathComponent("history.json") }

    override func setUp() async throws {
        _ = Self.writer
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "sheets only show while the app is on screen")
        await reset()
        let s = Settings.shared
        was = (r.url, r.writing, r.offline, OfflineBrain.shared.offline, s.approvalMode, a.log, s.levels, s.mannerRaw, s.helpers,
               try? Data(contentsOf: history), UserDefaults.standard.data(forKey: "runningTimers"), ActionLogStore.shared.writing)
        ActionLogStore.shared.writing = [.atomic]
        r.url = folder.appendingPathComponent("routines.json")
        r.writing = [.atomic]
        r.offline = { true }
        r.load()
        (s.approvalMode, s.helpers) = ("smart", [])
        Files.write("history.json", [Turn]())
        mem.reload()
        OfflineTimers.forgetAll()
        Tutor.shared.end()
    }

    override func tearDown() async throws {
        await reset()
        Protect.writer = Self.writer
        guard let was else { return }
        (r.url, r.writing, r.offline, OfflineBrain.shared.offline) = (was.url, was.writing, was.offline, was.brain)
        let s = Settings.shared
        (s.approvalMode, s.levels, s.mannerRaw, s.helpers, a.log) = (was.mode, was.levels, was.manner, was.helpers, was.log)
        ActionLogStore.shared.writing = was.logWriting
        if let turns = was.turns { try? turns.write(to: history) } else { try? FileManager.default.removeItem(at: history) }
        mem.reload()
        UserDefaults.standard.set(was.timers, forKey: "runningTimers")
        Tutor.shared.end()
        UndoStack.shared.clear()
        r.load()
        try? FileManager.default.removeItem(at: folder)
    }

    private func reset() async {
        a.pilotOpen = false
        a.cancelCurrent()
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    private func waitForSheet() async -> Bool {
        for _ in 0..<200 where a.consentPrompt == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        return a.consentPrompt != nil
    }

    private func routine(_ name: String, _ steps: [RoutineStep]) -> Routine { Routine(name: name, steps: steps, on: true) }
    private let text = "text 0612345678 saying I'm late"

    private func offlineText() async -> Bool? {
        await OfflineBrain.shared.handle(text, problem: nil).actions.first?.preapproved
    }

    func testAnotherServicesAnswerCountsAsOutsideOffline() async {
        let home = Settings.shared.provider
        let other: Provider = home == .openrouter ? .gemini : .openrouter
        mem.addTurn("hello", "Good day.", outside: false, service: home)
        let own = await offlineText()
        XCTAssertEqual(own, true)
        mem.addTurn("why is the sky blue", "Scattering.", outside: false, service: other)
        let after = await offlineText()
        XCTAssertEqual(after, false)
        // A harmless answer of the small local AI in between does not end it.
        mem.addTurn("and the sea", "Much the same.", outside: false, service: other, local: true)
        let later = await offlineText()
        XCTAssertEqual(later, false)
    }

    func testAnotherServicesAnswerCountsAsOutsideInARoutine() async {
        let other: Provider = Settings.shared.provider == .openrouter ? .gemini : .openrouter
        mem.addTurn("why is the sky blue", "Scattering.", outside: false, service: other)
        let out = await r.run(routine("Late", [RoutineStep(tool: "run_shortcut", args: ["name": "Lights"])]))
        XCTAssertEqual(out.actions.first?.origin, .outsideContent)
    }

    func testLeavingTheForgetSheetIsNotANo() async {
        mem.addTurn("hello", "Good day.", outside: false)
        let asked = Task { @MainActor in await Forgetting.heard("forget today's conversation") }
        let shown = await waitForSheet()
        XCTAssertTrue(shown)
        a.appEnteredBackground()
        let out = await asked.value
        XCTAssertEqual(out, "I need you to open Alfred to approve that, master.")
        XCTAssertEqual(mem.sessionTurns().count, 1)
    }

    func testLeavingTheTimerSheetIsNotANo() async {
        _ = OfflineTimers.add(label: "pasta", end: Date().addingTimeInterval(600))
        let asked = Task { @MainActor in await OfflineBrain.shared.handle("cancel my timer", problem: nil) }
        let shown = await waitForSheet()
        XCTAssertTrue(shown)
        a.appEnteredBackground()
        let out = await asked.value
        XCTAssertEqual(out.text, "I need you to open Alfred to approve that, master.")
        XCTAssertEqual(OfflineTimers.running().count, 1)
    }

    func testARoutinesWordsWaitWhileLocked() async {
        let pills = routine("Night", [RoutineStep(tool: "say", args: ["text": "Pills in the blue drawer."])])
        let locked = await DeviceLock.$assumed.withValue(true) { await r.run(pills) }
        XCTAssertFalse(locked.text.contains("blue drawer"), locked.text)
        XCTAssertTrue(locked.text.contains("until you unlock"), locked.text)
        let open = await DeviceLock.$assumed.withValue(false) { await r.run(pills) }
        XCTAssertEqual(open.text, "Pills in the blue drawer.")
    }

    func testALockedTimerStepDoesNotCountTheClockHelper() async {
        Settings.shared.helpers = [Helper(name: "Jarvis Timer", about: "Clock timer")]
        let was = FirstStart.shared.access
        defer { FirstStart.shared.access = was }
        FirstStart.shared.access = PermissionAccess(hearing: { .granted }, askHearing: { $0(true) }, notices: { .granted }, askNotices: {})
        let both = routine("Off", [RoutineStep(tool: "send_message", args: ["to": "0612345678", "body": "On my way"]),
                                   RoutineStep(tool: "set_timer", args: ["minutes": "5"])])
        let out = await DeviceLock.$assumed.withValue(true) { await r.run(both) }
        XCTAssertFalse(out.text.contains("only one thing"), out.text)
        XCTAssertEqual(OfflineTimers.running().count, 1, out.text)
        for t in OfflineTimers.running() { await OfflineTimers.cancel(t) }
    }

    func testANameHeardAsOneWordStartsTheRoutine() {
        XCTAssertNil(r.save(routine("Bed time", [RoutineStep(tool: "say", args: ["text": "Sleep well."])])))
        XCTAssertEqual(r.match("bedtime")?.name, "Bed time")
        XCTAssertEqual(r.match("Bed time.")?.name, "Bed time")
        XCTAssertNil(r.match("bed"))
        XCTAssertNil(r.match("bedtime story"))
    }

    func testTheSlidersComeBackFromABackup() throws {
        let s = Settings.shared
        s.setPersonality(Personality(4, 4, 3))
        let made = BackupSettings(s)
        s.choose(.formal)
        made.apply(to: s)
        XCTAssertEqual(s.levels, Personality(4, 4, 3))
        XCTAssertEqual(s.manner, .mix)
        // A file from before has the manner's name only.
        var old = (try JSONSerialization.jsonObject(with: JSONEncoder().encode(made)) as? [String: Any]) ?? [:]
        old["levels"] = nil
        old["manner"] = Manner.formal.rawValue
        try JSONDecoder().decode(BackupSettings.self, from: JSONSerialization.data(withJSONObject: old)).apply(to: s)
        XCTAssertEqual(s.levels, Personality(0, 0, 0))
        XCTAssertEqual(s.manner, .formal)
    }

    func testTheRestorePageSaysWhatWillNotStay() {
        let now = Date()
        var c = BackupContents()
        c.turns = [40, 50, 60, 1].map { Turn(u: "a", a: "b", date: now.addingTimeInterval(-Double($0) * 86400)) }
        let line = BackupView.tooOld(c, days: 30, now: now)
        XCTAssertTrue(line.contains("30 days") && line.contains("3 older exchanges"), line)
        XCTAssertEqual(BackupView.tooOld(c, days: 0, now: now), "")
        XCTAssertEqual(BackupView.tooOld(c, days: 365, now: now), "")
    }

    func testUndoingANoteWritesItProtected() async {
        let file = Files.root.appendingPathComponent("Jarvis Notes.md")
        let before = try? Data(contentsOf: file)
        defer { if let before { try? before.write(to: file) } else { try? FileManager.default.removeItem(at: file) } }
        try? Data("new\n".utf8).write(to: file)
        var written: [String] = []
        Protect.writer = { data, url, _ in written.append(url.lastPathComponent); try data.write(to: url) }
        UndoStack.shared.clear()
        UndoStack.shared.keep(.note(before: "old\n", after: "new\n", text: "new"))
        let asked = Task { @MainActor in await UndoStack.shared.heard("undo that") }
        let shown = await waitForSheet()
        XCTAssertTrue(shown)
        a.resolveConsent(true)
        _ = await asked.value
        XCTAssertTrue(written.contains("Jarvis Notes.md"), "\(written)")
    }

    func testTimersAreToldAndCancelledWithInternetToo() async {
        // Asked only on the way to the AI.
        var toAI = 0
        OfflineBrain.shared.offline = { toAI += 1; return false }
        _ = OfflineTimers.add(label: "pasta", end: Date().addingTimeInterval(600))
        let left = await a.answer("how long is left on the timer", speak: false)
        XCTAssertTrue(left.contains("pasta"), left)
        async let answer = a.answer("cancel my timer", speak: false)
        let shown = await waitForSheet()
        XCTAssertTrue(shown)
        XCTAssertEqual(a.consentPrompt?.title, "Cancel this timer?")
        a.resolveConsent(true)
        let said = await answer
        XCTAssertEqual(said, "Timer cancelled, master.")
        XCTAssertTrue(OfflineTimers.running().isEmpty)
        XCTAssertEqual(toAI, 0)
    }

    func testSentencesAboutSomethingElseAreLeftToTheAI() async {
        let brain = OfflineBrain.shared
        let none = await brain.ownTimer("how much time is left?")
        XCTAssertNil(none)
        let explicit = await brain.ownTimer("how long is left on the timer")
        XCTAssertEqual(explicit?.text, "I have no timer of mine running, master.")
        _ = OfflineTimers.add(label: "pasta", end: Date().addingTimeInterval(600))
        for words in ["turn off the sleep timer", "stop the music", "cancel my alarm", "how long is left on my parking"] {
            let out = await brain.ownTimer(words)
            XCTAssertNil(out, words)
        }
    }

    func testAQuizKeepsItsQuestionsLeft() async {
        Tutor.shared.put(tutoring: false, quizzing: true)
        OfflineBrain.shared.offline = { true }
        let quiz = await a.answer("how many questions are left", speak: false)
        XCTAssertFalse(quiz.contains("I have sent"), quiz)
        let usage = await a.answer("how many questions are left today", speak: false)
        XCTAssertTrue(usage.contains("I have sent"), usage)
    }
}
