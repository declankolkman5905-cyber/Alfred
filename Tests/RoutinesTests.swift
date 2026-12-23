import XCTest
@testable import Jarvis

/// The real gate and tools on a routines file of its own.
@MainActor final class RoutinesTests: XCTestCase {
    private let a = Assistant.shared
    private let r = Routines.shared
    private var saved: (url: URL, writing: Data.WritingOptions, offline: () -> Bool, mode: String, log: [LogLine])!
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("routines-tests-\(UUID().uuidString)")

    override func setUp() async throws {
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "sheets only show while the app is on screen")
        await reset()
        saved = (r.url, r.writing, r.offline, Settings.shared.approvalMode, a.log)
        r.url = folder.appendingPathComponent("routines.json")
        r.writing = [.atomic]
        r.offline = { true }
        r.load()
        Settings.shared.approvalMode = "smart"
    }

    override func tearDown() async throws {
        await reset()
        guard let saved else { return }
        (r.url, r.writing, r.offline) = (saved.url, saved.writing, saved.offline)
        Settings.shared.approvalMode = saved.mode
        a.log = saved.log
        r.load()
        try? FileManager.default.removeItem(at: folder)
    }

    private func reset() async {
        a.pilotOpen = false
        a.cancelCurrent()
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    private func routine(_ name: String, _ steps: [RoutineStep]) -> Routine { Routine(name: name, steps: steps, on: true) }
    private func say(_ text: String) -> RoutineStep { RoutineStep(tool: "say", args: ["text": text]) }
    private let battery = RoutineStep(tool: "device_status")
    private let torch = RoutineStep(tool: "flashlight", args: ["on": "true"])

    /// Runs it, answering each sheet in turn; the titles seen, in order.
    private func run(_ routine: Routine, _ answers: [Bool]) async -> (AgentOutcome, [String]) {
        let task = Task { await r.run(routine) }
        var titles: [String] = [], last: UUID?
        for answer in answers {
            for _ in 0..<300 where a.consentPrompt == nil || a.consentPrompt?.id == last { try? await Task.sleep(nanoseconds: 10_000_000) }
            guard let sheet = a.consentPrompt, sheet.id != last else { break }
            last = sheet.id
            titles.append(sheet.title)
            a.resolveConsent(answer, requestID: sheet.id)
        }
        // A sheet nobody expected is named, and refused.
        let done = Task { _ = await task.value }
        for _ in 0..<50 {
            try? await Task.sleep(nanoseconds: 10_000_000)
            if let sheet = a.consentPrompt, sheet.id != last { last = sheet.id; titles.append("extra: " + sheet.title); a.resolveConsent(false, requestID: sheet.id) }
        }
        await done.value
        return (await task.value, titles)
    }

    func testReadyMadeOnesAreThereAndOff() {
        XCTAssertEqual(r.list.map(\.name), ["Good morning", "Good night", "Leaving home"])
        XCTAssertFalse(r.list.contains { $0.on })
        for one in r.list { XCTAssertNil(Routines.problem(one, others: []), one.name) }
        XCTAssertNil(r.match("good night"))
    }

    func testOnlyTheWholeNameStartsIt() {
        var night = r.list[1]
        night.on = true
        XCTAssertNil(r.save(night))
        for words in ["good night", "Good night, Alfred.", "run my good night routine", "please start the Good Night routine"] {
            XCTAssertEqual(r.match(words)?.id, night.id, words)
        }
        for words in ["I had a good night", "good night moon", "don't run my good night routine", "what is a good night routine"] {
            XCTAssertNil(r.match(words), words)
        }
    }

    func testStepsRunInOrderAndAreSummedUp() async {
        Settings.shared.approvalMode = "always"
        let (out, sheets) = await run(routine("Desk", [say("First."), battery, torch, say("Last.")]), [true, false, true])
        XCTAssertEqual(sheets, ["Read iPhone status?", "Turn on the flashlight?", "Go on with your routine?"])
        XCTAssertTrue(out.text.hasPrefix("Battery "), out.text)
        XCTAssertTrue(out.text.hasSuffix("; I didn't switch the flashlight, master. First. Last."), out.text)
    }

    func testARefusedStepAsksAndGoesOnOnlyWithAYes() async {
        Settings.shared.approvalMode = "always"
        let steps = [torch, battery, say("All done.")]
        let (on, sheets) = await run(routine("Desk", steps), [false, true, true])
        XCTAssertEqual(sheets, ["Turn on the flashlight?", "Go on with your routine?", "Read iPhone status?"])
        XCTAssertTrue(on.text.hasPrefix("I didn't switch the flashlight; battery "), on.text)
        XCTAssertTrue(on.text.hasSuffix("All done."), on.text)
        let (off, asked) = await run(routine("Desk", steps), [false, false])
        XCTAssertEqual(asked, ["Turn on the flashlight?", "Go on with your routine?"])
        XCTAssertEqual(off.text, "I didn't switch the flashlight, master. I've stopped there.")
    }

    func testStopInTheMiddleEndsEverything() async {
        Settings.shared.approvalMode = "always"
        let task = Task { await r.run(routine("Desk", [torch, battery, say("All done.")])) }
        for _ in 0..<300 where a.consentPrompt == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        r.heardNo("Alfred, stop")
        a.resolveConsent(false)
        let out = await task.value
        XCTAssertNil(a.consentPrompt)
        XCTAssertTrue(out.text.hasSuffix("I've stopped there."), out.text)
        XCTAssertFalse(out.text.contains("All done"))

        a.run("run my desk routine", speak: false)
        XCTAssertNil(r.save(routine("Desk", [torch, battery])))
        a.run("desk", speak: false)
        for _ in 0..<300 where a.consentPrompt == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(a.consentPrompt?.title, "Turn on the flashlight?")
        a.cancelCurrent()
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(a.consentPrompt, "Stop asks nothing more")
    }

    func testADeletingStepAsksInEveryApprovalMode() async {
        _ = MemoryStore.shared.remember("The test teapot is blue")
        defer { MemoryStore.shared.delete(MemoryStore.shared.matches("test teapot")) }
        let wipe = routine("Tidy", [RoutineStep(tool: "forget", args: ["about": "test teapot"])])
        for mode in ["smart", "always", "junk"] {
            Settings.shared.approvalMode = mode
            let (_, sheets) = await run(wipe, [false])
            XCTAssertEqual(sheets, ["Delete saved memory?"], mode)
            XCTAssertEqual(MemoryStore.shared.matches("test teapot").count, 1, mode)
        }
        for tool in ["forget", "delete_reminder", "delete_event"] {
            for mode in ["smart", "always"] { XCTAssertNotEqual(ConsentPolicy.decide(tool, OriginFacts(), mode: mode), .run, tool) }
        }
    }

    func testWhatSendsIsShownEveryTime() async {
        for step in [RoutineStep(tool: "send_message", args: ["to": "07700900123", "body": "don't call, I'm late"]),
                     RoutineStep(tool: "call", args: ["number": "07700900123"])] {
            let (out, sheets) = await run(routine("Late", [step]), [])
            XCTAssertEqual(sheets, [])
            XCTAssertEqual(out.actions.first?.tool, step.tool)
            XCTAssertEqual(out.actions.first?.preapproved, false, step.tool)
        }
    }

    func testTheAlarmIsAskedForAndANoIsNoFailure() async {
        let night = routine("Bed", [RoutineStep(tool: "set_alarm", args: ["time": "07:00", "ask": "yes"]), say("Sleep well.")])
        let (out, sheets) = await run(night, [false])
        XCTAssertEqual(sheets, ["Set an alarm?"])
        XCTAssertEqual(out.text, "No alarm, master. Sleep well.")
    }

    func testStepsThatCanRunWithoutInternetDo() async {
        let (out, sheets) = await run(routine("Away", [RoutineStep(tool: "get_weather"), battery]), [true])
        XCTAssertEqual(sheets, ["Go on with your routine?"])
        XCTAssertTrue(out.text.hasPrefix("I need the internet for the weather; battery "), out.text)
    }

    func testALockedPhoneStopsAtWhatMustBeAsked() async {
        let out = await DeviceLock.$assumed.withValue(true) { await r.run(routine("Desk", [battery, RoutineStep(tool: "list_reminders", args: ["scope": "today"]), say("After.")])) }
        XCTAssertNil(a.consentPrompt)
        XCTAssertTrue(out.text.hasSuffix("\(DeviceLock.line) I've stopped there."), out.text)
    }

    func testNamesThatMeanSomethingElseOrAreTakenAreRefused() {
        for name in ["stop", "Undo", "Yes", "no thanks", "Alfred", "cancel the night", "check yourself", "be more sarcastic",
                     "set a timer for 5 minutes", "tutor mode", "run", " "] {
            XCTAssertNotNil(r.save(routine(name, [battery])), name)
        }
        for name in ["good night", "Good Night routine", "my good night"] {
            XCTAssertEqual(r.save(routine(name, [battery])), "You already have a routine by that name, master.", name)
        }
        XCTAssertNil(r.save(routine("Gym time", [battery])))
        XCTAssertEqual(r.list.count, 4)
    }

    func testStepsOutsideTheListAreRefused() {
        for step in [RoutineStep(tool: "open_url", args: ["url": "https://example.com"]), RoutineStep(tool: "start_pilot", args: ["goal": "x"]),
                     RoutineStep(tool: "device_status", args: ["extra": "1"]), RoutineStep(tool: "flashlight", args: ["on": "maybe"]),
                     RoutineStep(tool: "set_alarm", args: ["time": "soon", "ask": "no"]), say(" ")] {
            XCTAssertNotNil(r.save(routine("Odd", [step])), step.tool)
        }
        XCTAssertNotNil(r.save(routine("Long", Array(repeating: battery, count: 9))))
    }

    func testAnUnknownToolABrokenOrAnEditedFileGivesNoRoutine() throws {
        XCTAssertNil(r.save(routine("Gym time", [battery])))
        let good = try Data(contentsOf: r.url)
        XCTAssertEqual(Routines.decode(good)?.count, 4)
        let edited = Data(String(decoding: good, as: UTF8.self).replacingOccurrences(of: "Gym time", with: "Gym hour").utf8)
        let unknown = Routines.encode(r.list + [routine("Odd", [RoutineStep(tool: "open_url", args: ["url": "https://example.com"])])])
        for bad in [edited, unknown, Data("{".utf8), Data()] {
            try bad.write(to: r.url)
            r.load()
            XCTAssertTrue(r.unreadable)
            XCTAssertEqual(r.list, [])
            XCTAssertEqual(r.save(routine("New one", [battery])), Routines.unreadableLine)
            XCTAssertEqual(try Data(contentsOf: r.url), bad, "it is not written over")
        }
    }

    func testTheSummaryIsShortAndVoiceOverNamesEachStep() {
        let events = RoutineStep(tool: "list_events", args: ["day": "tomorrow"])
        let list = "- Dec 22, 2026 at 9:00 AM to 10:00 AM: Today's thing\n- Dec 23, 2026 at 9:00 AM to 10:00 AM: Dentist"
        XCTAssertEqual(Routines.fact(events, list, tomorrow: true, today: "Dec 22, 2026"), "1 appointment tomorrow: Dentist")
        XCTAssertEqual(Routines.fact(RoutineStep(tool: "list_reminders"), "- a\n- b (due x)\n- c\n- d"), "4 reminders: a, b, c and 1 more")
        XCTAssertEqual(Routines.stepLabel(torch, 2, of: 3), "Step 2 of 3, Flashlight, On: Yes")
    }
}
