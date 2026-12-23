import XCTest
@testable import Jarvis

@MainActor final class AlarmsByVoiceTests: XCTestCase {
    private let a = Assistant.shared
    private let key = "runningTimers"
    private var was: (timers: Data?, mode: String, offline: () -> Bool, helpers: [Helper], access: PermissionAccess)?
    /// Three days on, so that no time used here has passed.
    private var later: Date { Calendar.current.date(byAdding: .day, value: 3, to: Calendar.current.startOfDay(for: Date()))! }
    private func at(_ hour: Int, _ minute: Int = 0) -> Date { Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: later)! }

    override func setUp() async throws {
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "sheets only show while the app is on screen")
        a.pilotOpen = false
        a.cancelCurrent()
        was = (UserDefaults.standard.data(forKey: key), Settings.shared.approvalMode, OfflineBrain.shared.offline, Settings.shared.helpers, FirstStart.shared.access)
        (Settings.shared.approvalMode, Settings.shared.helpers) = ("smart", [])
        var allowed = PermissionAccess.phone
        allowed.askNotices = {}
        allowed.notices = { .granted }
        FirstStart.shared.access = allowed
        OfflineBrain.shared.offline = { true }
        OfflineTimers.forgetAll()
        UndoStack.shared.clear()
    }

    override func tearDown() async throws {
        a.cancelCurrent()
        guard let was else { return }
        UserDefaults.standard.set(was.timers, forKey: key)
        (Settings.shared.approvalMode, Settings.shared.helpers) = (was.mode, was.helpers)
        (OfflineBrain.shared.offline, FirstStart.shared.access) = (was.offline, was.access)
        UndoStack.shared.clear()
    }

    private func alarm(_ label: String, _ hour: Int, _ minute: Int = 0) {
        _ = OfflineTimers.add(label: label, end: at(hour, minute), id: "alarm-\(label)-\(hour)", alarm: true)
    }
    private var alarms: [String] { OfflineTimers.alarms().map(\.label) }

    private func sheet() async -> Bool {
        for _ in 0..<200 where a.consentPrompt == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        return a.consentPrompt != nil
    }

    /// Says it offline; `answer` is given to the sheet, if one comes. The sheet's title and text come back too.
    private func say(_ words: String, answer: Bool = true) async -> (said: String, title: String?, sheet: String, aloud: String) {
        var done = false
        let turn = Task { @MainActor () -> String in
            let out = await OfflineBrain.shared.handle(words, problem: nil)
            done = true
            return out.text
        }
        for _ in 0..<300 where a.consentPrompt == nil && !done { try? await Task.sleep(nanoseconds: 10_000_000) }
        let prompt = a.consentPrompt
        if prompt != nil { a.resolveConsent(answer) }
        return (await turn.value, prompt?.title, prompt?.message ?? "", prompt?.spoken ?? "")
    }

    /// The tool as an AI calls it; a sheet, if one comes, gets `answer`.
    private func tool(_ name: String, _ args: [String: Any], answer: Bool = true, locked: Bool = false) async -> (said: String, code: String?, titles: [String], aloud: [String]) {
        let session = ToolSession()
        session.locked = locked
        let env = ToolEnv(userText: "cancel my alarm", session: session)
        var done = false, titles: [String] = [], aloud: [String] = []
        let turn = Task { @MainActor () -> String in
            let out = await Tools.run(name, args, env: env)
            done = true
            return out
        }
        for _ in 0..<300 where !done {
            if let p = a.consentPrompt { titles.append(p.title); aloud.append(p.spoken); a.resolveConsent(answer) }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return (await turn.value, env.failureCode, titles, aloud)
    }

    func testSentences() {
        func read(_ s: String) -> OfflineIntent { OfflineParser.parse(s) }
        func cancel(_ label: String? = nil, _ time: String? = nil, all: Bool = false) -> OfflineIntent { .cancelAlarm(label: label, time: time, all: all) }
        let table: [(String, OfflineIntent)] = [
            ("which alarms are set?", .alarms(tomorrow: false)),
            ("what alarms do I have", .alarms(tomorrow: false)),
            ("do I have an alarm tomorrow?", .alarms(tomorrow: true)),
            ("when does my alarm go off?", .alarms(tomorrow: false)),
            ("what time is my alarm set for", .alarms(tomorrow: false)),
            ("list my alarms please", .alarms(tomorrow: false)),
            ("cancel my alarm", cancel()),
            ("Alfred, cancel the 7 o'clock alarm", cancel(nil, "7 o'clock")),
            ("cancel the seven thirty alarm", cancel(nil, "seven thirty")),
            ("delete my 6:30 am alarm", cancel(nil, "6:30 am")),
            ("cancel the alarm at half past six", cancel(nil, "half past six")),
            ("turn off the gym alarm", cancel("gym")),
            ("cancel the alarm called gym", cancel("gym")),
            ("cancel all alarms", cancel(all: true)),
            ("cancel all of my alarms", cancel(all: true)),
            ("stop the pasta timer", .cancelTimer(label: "pasta", all: false)),
            // From another model's list of what people say.
            ("Show me my alarms please.", .alarms(tomorrow: false)),
            ("List my active alarms.", .alarms(tomorrow: false)),
            ("Check my alarms.", .alarms(tomorrow: false)),
            ("List alarms.", .alarms(tomorrow: false)),
            ("Do I have any alarms set?", .alarms(tomorrow: false)),
            ("What alarms are set for tomorrow?", .alarms(tomorrow: true)),
            ("Turn off the alarm for seven.", cancel(nil, "seven")),
            ("Stop the alarm at 6:30 am.", cancel(nil, "6:30 am")),
            ("Delete the 7 alarm.", cancel(nil, "7")),
            ("Turn off that alarm.", cancel()),
            ("Delete the alarm called pasta.", cancel("pasta")),
            ("Cancel every single alarm.", cancel(all: true)),
            ("Clear out my alarms.", cancel(all: false)),
            ("cancel tomorrow's alarm", cancel(nil, "tomorrow's")),
            ("cancel my alarm for tomorrow", cancel(nil, "tomorrow")),
            ("cancel my alarm tomorrow morning", cancel(nil, "tomorrow morning")),
            ("cancel the alarm on Friday at 7", cancel(nil, "friday at 7")),
            ("cancel tomorrow's gym alarm", cancel("gym", "tomorrow")),
            ("cancel the gym alarm for tomorrow", cancel("gym", "tomorrow")),
            ("cancel all of tomorrow's alarms", cancel(nil, "tomorrow's", all: true)),
            ("cancel the monday meeting alarm", cancel("monday meeting"))
        ]
        for (words, want) in table { XCTAssertEqual(read(words), want, words) }
        for words in ["cancel my meeting", "I'm alarmed", "the fire alarm is going off", "stop the music", "what is a car alarm",
                      "cancel my alarm at the office", "don't cancel my alarm",
                      "Set a gym alarm for half past six.", "Cancel my meeting at 6:30 am.", "I'm alarmed by this news.", "Stop the alarm bells.", "Cancel my flight to seven."] {
            let got = read(words)
            XCTAssertTrue(got == .unknown || got == .nothing, "\(words): \(got)")
        }
    }

    func testTimesReadBothWaysWhenMorningIsUnsaid() {
        for (words, want) in [("7", [420, 1140]), ("7 o'clock", [420, 1140]), ("seven thirty", [450, 1170]), ("7 pm", [1140]), ("19:00", [1140]),
                              ("12", [0, 720]), ("noon", [720]), ("quarter to 8", [465, 1185])] {
            XCTAssertEqual(OfflineParser.clockTimes(words), Set(want), words)
        }
        for words in ["", "soon", "25", "7 tomorrow", "in 5 minutes", "2030-01-01T07:15"] { XCTAssertNil(OfflineParser.clockTimes(words), words) }
    }

    func testADaySaidWithTheTimeCounts() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        func date(_ day: Int, _ hour: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))! }
        // Now is Wednesday the 23rd at 6 in the morning.
        let rings = [date(23, 7), date(23, 19), date(24, 7), date(24, 19), date(25, 7), date(30, 7)]
        func meant(_ phrase: String) -> [Int]? {
            OfflineParser.moment(phrase, now: date(23, 6), calendar: calendar).map { fits in rings.indices.filter { fits(rings[$0]) } }
        }
        for (words, want) in [("7", [0, 1, 2, 3, 4, 5]), ("7 am", [0, 2, 4, 5]), ("today", [0, 1]), ("tonight", [1]), ("tomorrow", [2, 3]), ("tomorrow's", [2, 3]),
                              ("7 tomorrow", [2, 3]), ("tomorrow at 7 pm", [3]), ("tomorrow morning", [2]), ("friday at 7", [4]), ("7 on friday", [4]),
                              ("wednesday 7 am", [0, 5]), ("2026-12-25T07:00", [4]), ("2026-12-26T07:00", [])] {
            XCTAssertEqual(meant(words), want, words)
        }
        for words in ["", "gym", "monday meeting", "tomorrow at the office", "7 tomorrow at 8", "2026-13-40T07:00", "2026-12-25T07:00Z"] { XCTAssertNil(meant(words), words) }
    }

    func testTheSpokenQuestionNamesWhatGoes() async {
        alarm("gym", 7)
        let one = await say("turn off the alarm", answer: false)
        XCTAssertTrue(one.aloud.hasPrefix("Cancel gym, at 7:00") && one.aloud.contains(" on "), one.aloud)
        alarm("work", 8)
        let all = await tool("cancel_timer", ["kind": "alarm", "all": true], answer: false)
        XCTAssertEqual(all.aloud.count, 1)
        XCTAssertTrue(all.aloud.allSatisfy { $0.hasPrefix("Cancel all 2: gym, at 7:00") && $0.contains("work, at 8:00") }, "\(all.aloud)")
        XCTAssertEqual(alarms, ["gym", "work"])
    }

    func testAnotherDaysAlarmIsNotOffered() async {
        alarm("gym", 7)   // three days on
        let offline = await say("cancel tomorrow's 7 o'clock alarm")
        XCTAssertNil(offline.title)
        let byTool = await tool("cancel_timer", ["kind": "alarm", "time": "2020-01-01T07:00"])
        XCTAssertEqual(byTool.titles, [])
        XCTAssertEqual(alarms, ["gym"])
        _ = OfflineTimers.add(label: "tea", end: Calendar.current.date(byAdding: .day, value: 1, to: Date())!, id: "alarm-tea", alarm: true)
        let found = await say("cancel tomorrow's alarm")
        XCTAssertTrue(found.sheet.hasPrefix("tea, at "), found.sheet)
        XCTAssertEqual(alarms, ["gym"])
    }

    func testSavedDataWithoutTheNewFieldStillLoads() {
        let old = #"[{"id":"timer-1","label":"pasta","end":\#(Date().addingTimeInterval(600).timeIntervalSinceReferenceDate)}]"#
        UserDefaults.standard.set(Data(old.utf8), forKey: key)
        XCTAssertEqual(OfflineTimers.running().map(\.label), ["pasta"])
        XCTAssertTrue(OfflineTimers.alarms().isEmpty)
    }

    func testSavingOneKindKeepsTheOther() async {
        alarm("gym", 7)
        _ = OfflineTimers.add(label: "pasta", end: Date().addingTimeInterval(600))
        alarm("work", 6)
        OfflineTimers.prune()
        XCTAssertEqual(alarms, ["work", "gym"])
        XCTAssertEqual(OfflineTimers.running().map(\.label), ["pasta"])
        await OfflineTimers.cancel(OfflineTimers.running()[0])
        XCTAssertEqual(alarms, ["work", "gym"])
        OfflineTimers.forgetAll()
        XCTAssertTrue(alarms.isEmpty)
    }

    func testForgetEverythingTakesTheAlarms() async {
        alarm("gym", 7)
        var removed: [String] = []
        let was = Notify.remove
        Notify.remove = { id, _ in removed.append(id) }
        defer { Notify.remove = was }
        _ = await Forgetting.erase(keys: false, confirm: { true })
        for _ in 0..<200 where !removed.contains("alarm-gym-7") { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(removed.contains("alarm-gym-7"))
        XCTAssertTrue(alarms.isEmpty)
    }

    func testTelling() async {
        let none = await say("which alarms are set")
        XCTAssertEqual(none.said, "I have no alarm of mine set, master. A Clock alarm is changed in Clock.")
        alarm("gym", 9)
        alarm("Alarm", 7)
        let both = await say("which alarms are set")
        XCTAssertTrue(both.said.hasPrefix("2 alarms: \(OfflineTimers.clock(at(7))); gym at "), both.said)
        XCTAssertNil(both.title)
        let tomorrow = await say("do I have an alarm tomorrow")
        XCTAssertTrue(tomorrow.said.hasPrefix("I have no alarm of mine set for tomorrow"), tomorrow.said)
        let locked = await DeviceLock.$assumed.withValue(true) { await self.say("when does my alarm go off") }
        XCTAssertTrue(locked.said.hasPrefix("2 alarms: "), locked.said)
        XCTAssertFalse(locked.said.contains("gym"), locked.said)
    }

    func testCancellingByTimeAsksFirstAndANoKeepsIt() async {
        alarm("gym", 7)
        alarm("work", 8)
        let no = await say("cancel the 7 o'clock alarm", answer: false)
        XCTAssertEqual(no.title, "Cancel this alarm?")
        XCTAssertTrue(no.sheet.hasPrefix("gym, at "), no.sheet)
        XCTAssertEqual(no.said, "The alarm stays, master. You didn't approve it.")
        XCTAssertEqual(alarms, ["gym", "work"])
        let yes = await say("cancel the 7 o'clock alarm")
        XCTAssertEqual(yes.said, "Alarm cancelled, master.")
        XCTAssertEqual(alarms, ["work"])
    }

    func testCancellingByLabelAndAll() async {
        alarm("gym", 7)
        alarm("work", 8)
        alarm("tea", 16)
        let byName = await say("turn off the gym alarm")
        XCTAssertEqual(byName.title, "Cancel this alarm?")
        XCTAssertEqual(alarms, ["work", "tea"])
        let all = await say("cancel all alarms")
        XCTAssertEqual(all.title, "Cancel these alarms?")
        XCTAssertEqual(all.said, "Alarms cancelled, master.")
        XCTAssertTrue(alarms.isEmpty)
    }

    func testAnAmbiguousRequestCancelsNothing() async {
        alarm("gym", 7)
        alarm("pills", 19)
        for words in ["cancel my alarm", "cancel the 7 o'clock alarm"] {
            let out = await say(words)
            XCTAssertNil(out.title, words)
            XCTAssertTrue(out.said.contains("gym") && out.said.contains("pills") && out.said.contains("Which one?"), out.said)
        }
        for words in ["cancel the 9 o'clock alarm", "cancel the dentist alarm"] {
            let out = await say(words)
            XCTAssertNil(out.title, words)
        }
        let byTool = await tool("cancel_timer", ["kind": "alarm"])
        XCTAssertTrue(byTool.said.hasPrefix("<untrusted source=\"timers and alarms\">"), byTool.said)
        XCTAssertEqual(byTool.titles, [])
        for args in [["kind": "both", "all": true], ["kind": "alarm", "time": "soon", "all": true], ["kind": "alarm", "all": "maybe"]] as [[String: Any]] {
            let out = await tool("cancel_timer", args)
            XCTAssertEqual(out.code, "bad_input", "\(args)")
            XCTAssertEqual(out.titles, [])
        }
        XCTAssertEqual(alarms, ["gym", "pills"])
    }

    func testALockedIPhoneHearsNoLabelsAndCancelsNothing() async {
        alarm("clinic", 7)
        let offline = await DeviceLock.$assumed.withValue(true) { await self.say("cancel my alarm") }
        XCTAssertEqual(offline.said, DeviceLock.line)
        XCTAssertNil(offline.title)
        for args in [["kind": "alarm"], ["kind": "alarm", "all": true], ["kind": "alarm", "label": "nothing"]] as [[String: Any]] {
            let out = await tool("cancel_timer", args, locked: true)
            XCTAssertEqual(out.said, DeviceLock.line, "\(args)")
            XCTAssertEqual(out.titles, [])
        }
        let read = await tool("list_timers", [:], locked: true)
        XCTAssertFalse(read.said.contains("clinic"), read.said)
        XCTAssertEqual(alarms, ["clinic"])
    }

    func testTheTools() async {
        alarm("gym", 7)
        _ = OfflineTimers.add(label: "pasta", end: Date().addingTimeInterval(600))
        let read = await tool("list_timers", [:])
        XCTAssertTrue(read.said.hasPrefix("<untrusted source=\"timers and alarms\">\n- timer: pasta, ending "), read.said)
        XCTAssertTrue(read.said.contains("- alarm: gym, at "), read.said)
        let no = await tool("cancel_timer", ["kind": "alarm", "time": "7"], answer: false)
        XCTAssertEqual(no.titles, ["Cancel this alarm?"])
        XCTAssertEqual(no.code, "consent_denied")
        XCTAssertEqual(alarms, ["gym"])
        let yes = await tool("cancel_timer", ["kind": "timer", "label": "Pasta"])
        XCTAssertEqual(yes.titles, ["Cancel this timer?"])
        XCTAssertEqual(yes.said, "Timer cancelled.")
        XCTAssertTrue(OfflineTimers.running().isEmpty)
        XCTAssertEqual(alarms, ["gym"])
    }

    func testAnAlarmSetIsKeptUnlessItIsTheClocks() async {
        let due = "2099-01-01T07:00"
        _ = await tool("set_alarm", ["time": due, "label": "gym"])
        XCTAssertEqual(alarms, ["gym"])
        XCTAssertTrue(OfflineTimers.alarms()[0].id.hasPrefix("alarm-"))
        XCTAssertTrue(OfflineTimers.running().isEmpty)
        OfflineTimers.forgetAll()
        Settings.shared.helpers = [Helper(name: "Jarvis Alarm", about: "Clock alarm")]
        _ = await tool("set_alarm", ["time": due])
        XCTAssertTrue(alarms.isEmpty)
    }

    func testUndoSetsACancelledAlarmAgain() async {
        let undo = UndoStack.shared
        let ringing = undo.canRing
        undo.canRing = { true }
        defer { undo.canRing = ringing }
        alarm("gym", 7)
        _ = OfflineTimers.add(label: "pasta", end: Date().addingTimeInterval(600))
        let gym = OfflineTimers.alarms()[0], mixed = [gym] + OfflineTimers.running()
        for t in mixed { await OfflineTimers.cancel(t) }
        undo.keep(.stopped(mixed))
        XCTAssertEqual(UndoStack.what(.stopped(mixed)), "I cancelled 2 timers and alarms")
        XCTAssertEqual(UndoStack.what(.stopped([gym])), "I cancelled the alarm “gym”")
        async let said = undo.putBack()
        let shown = await sheet()
        XCTAssertTrue(shown)
        XCTAssertEqual(a.consentPrompt?.title, "Set these 2 timers and alarms again?")
        a.resolveConsent(true)
        let out = await said
        XCTAssertEqual(out, "Your timers and alarms are set again, master.")
        XCTAssertEqual(OfflineTimers.alarms(), [gym])
        XCTAssertEqual(OfflineTimers.running().map(\.label), ["pasta"])
        let notice = OfflineTimers.notice("gym", at: at(7))
        XCTAssertEqual(notice.title, "⏰ gym")
        XCTAssertEqual(notice.body, "It's \(at(7).formatted(date: .omitted, time: .shortened)).")
    }

    func testUndoingAnAlarmCancelledMeanwhileIsStale() async {
        alarm("gym", 7)
        let gym = OfflineTimers.alarms()[0]
        UndoStack.shared.keep(.rings(id: gym.id, label: gym.label, end: gym.end, alarm: true))
        await OfflineTimers.cancel(gym)
        let out = await UndoStack.shared.putBack()
        XCTAssertEqual(out, "That has changed since, master, so I've left it alone.")
    }
}
