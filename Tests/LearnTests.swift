import XCTest
@testable import Jarvis

/// "Alfred, learn this": the text parser, saving a lesson as a routine, listing, forgetting and the gate.
@MainActor final class LearnTests: XCTestCase {
    private let a = Assistant.shared
    private let learn = LearnStore.shared
    private let r = Routines.shared
    private var saved: (url: URL, writing: Data.WritingOptions, mode: String, log: [LogLine])!
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("learn-tests-\(UUID().uuidString)")

    override func setUp() async throws {
        await reset()
        saved = (r.url, r.writing, Settings.shared.approvalMode, a.log)
        r.url = folder.appendingPathComponent("routines.json")
        r.writing = [.atomic]
        r.load()
        Settings.shared.approvalMode = "always"
    }

    override func tearDown() async throws {
        await reset()
        guard let saved else { return }
        (r.url, r.writing) = (saved.url, saved.writing)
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

    private func lesson(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> (name: String, steps: [RoutineStep])? {
        guard case .lesson(let name, let steps)? = LearnParser.parse(text) else {
            XCTFail("no lesson from: \(text)", file: file, line: line)
            return nil
        }
        return (name, steps)
    }

    private func problem(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> String? {
        guard case .problem(let why)? = LearnParser.parse(text) else {
            XCTFail("expected a problem from: \(text)", file: file, line: line)
            return nil
        }
        return why
    }

    // MARK: text

    func testOnlyLearnThisIsALesson() {
        XCTAssertNil(LearnParser.parse("what is the weather"))
        XCTAssertNil(LearnParser.parse("I want to learn this"))
        XCTAssertNil(LearnParser.parse(""))
        XCTAssertEqual(problem("learn this"), LearnParser.howLine)
        XCTAssertNotNil(problem("learn this: Friday tidy up"))
        XCTAssertNotNil(problem("learn this: Friday tidy up = "))
        XCTAssertNotNil(problem("learn this: = say hi"))
    }

    func testOneLessonBecomesAStepsRoutine() {
        guard let l = lesson("Alfred, learn this: Friday tidy up = say Time to tidy; turn on the flashlight; set a timer for 10 minutes") else { return }
        XCTAssertEqual(l.name, "Friday tidy up")
        XCTAssertEqual(l.steps.map(\.tool), ["say", "flashlight", "set_timer"])
        XCTAssertEqual(l.steps[0].args, ["text": "Time to tidy"])
        XCTAssertEqual(l.steps[1].args, ["on": "true"])
        XCTAssertEqual(l.steps[2].args, ["minutes": "10"])
        // No wake word works too, and every step is one the routine engine knows.
        guard let bare = lesson("learn this: Quick check = battery") else { return }
        XCTAssertEqual(bare.steps.map(\.tool), ["device_status"])
        for step in l.steps + bare.steps { XCTAssertNil(Routines.stepProblem(step)) }
    }

    func testThenAndCommasStartNewSteps() {
        guard let l = lesson("learn this: Bedtime = set an alarm for 7 am and ask me first, say Sleep well") else { return }
        XCTAssertEqual(l.steps.map(\.tool), ["set_alarm", "say"])
        XCTAssertEqual(l.steps[0].args, ["time": "07:00", "ask": "yes"])
        XCTAssertEqual(l.steps[1].args, ["text": "Sleep well"])
        guard let t = lesson("learn this: Dim = flashlight on then brightness 40 then say dim") else { return }
        XCTAssertEqual(t.steps.map(\.tool), ["flashlight", "set_brightness", "say"])
        XCTAssertEqual(t.steps[1].args, ["level": "40"])
        // A comma inside a message does not cut the step in two.
        guard let m = lesson("learn this: Late = text 07700900123 saying I am late, sorry") else { return }
        XCTAssertEqual(m.steps.count, 1)
        XCTAssertEqual(m.steps[0].args, ["to": "07700900123", "body": "I am late, sorry"])
    }

    func testEveryKindAlfredCanLearn() {
        let cases: [(String, String, [String: String])] = [
            ("say hello there", "say", ["text": "hello there"]),
            ("weather in Paris", "get_weather", ["place": "Paris"]),
            ("weather", "get_weather", [:]),
            ("agenda for tomorrow", "list_events", ["day": "tomorrow"]),
            ("my calendar", "list_events", ["day": "today"]),
            ("reminders all", "list_reminders", ["scope": "all"]),
            ("battery", "device_status", [:]),
            ("flashlight off", "flashlight", ["on": "false"]),
            ("set a timer for 5 minutes called tea", "set_timer", ["minutes": "5", "label": "tea"]),
            ("set an alarm for 19:30", "set_alarm", ["time": "19:30", "ask": "no"]),
            ("remind me to take the bins out at 6 pm", "create_reminder", ["title": "take the bins out", "due": "18:00"]),
            ("remind me to stretch", "create_reminder", ["title": "stretch"]),
            ("set brightness to 40%", "set_brightness", ["level": "40"]),
            ("open the Maps app", "open_app", ["name": "Maps"]),
            ("play jazz on Spotify", "play_music", ["query": "jazz", "app": "spotify"]),
            ("play jazz", "play_music", ["query": "jazz", "app": "apple"]),
            ("directions to school walking", "directions", ["destination": "school", "mode": "walking"]),
            ("directions to work by bus", "directions", ["destination": "work", "mode": "transit"]),
            ("directions to home", "directions", ["destination": "home", "mode": "driving"]),
            ("text 07700900123 saying I am late", "send_message", ["to": "07700900123", "body": "I am late"]),
            ("call 07700900123", "call", ["number": "07700900123"]),
            ("email sam@example.com about tea saying bring milk", "send_email", ["to": "sam@example.com", "subject": "tea", "body": "bring milk"]),
            ("run shortcut Night light", "run_shortcut", ["name": "Night light"]),
            ("forget the test teapot", "forget", ["about": "the test teapot"])
        ]
        for (sentence, tool, args) in cases {
            let step = LearnParser.step(sentence)
            XCTAssertEqual(step?.tool, tool, sentence)
            XCTAssertEqual(step?.args ?? [:], args, sentence)
            if let step { XCTAssertNil(Routines.stepProblem(step), sentence) }
        }
    }

    func testTimesAndBadSteps() {
        XCTAssertEqual(LearnParser.clock("7"), "07:00")
        XCTAssertEqual(LearnParser.clock("7:05"), "07:05")
        XCTAssertEqual(LearnParser.clock("12 am"), "00:00")
        XCTAssertEqual(LearnParser.clock("12 pm"), "12:00")
        XCTAssertEqual(LearnParser.clock("7.30 pm"), "19:30")
        for bad in ["25:00", "7:75", "13 pm", "0 am", "soon"] { XCTAssertNil(LearnParser.clock(bad), bad) }

        let unknown = problem("learn this: Magic = do a backflip; say hi")
        XCTAssertTrue(unknown?.contains("do a backflip") == true, unknown ?? "nil")
        XCTAssertNotNil(problem("learn this: Bad alarm = set an alarm for 25:00"))
        XCTAssertNotNil(problem("learn this: Bad timer = set a timer for zero minutes"))
        // A name that already means something else is refused when it is saved, by the same rules as Settings.
        _ = lesson("learn this: stop = say hi")
        XCTAssertNotNil(r.save(Routine(name: "stop", steps: [RoutineStep(tool: "device_status")], on: true)))
    }

    // MARK: voice

    func testTeachingSavesAHeardRoutine() async {
        let out = await learn.heard("Alfred, learn this: Friday tidy up = say Time to tidy")
        XCTAssertTrue(out?.text.hasPrefix("Learned") == true, out?.text ?? "nil")
        let saved = r.list.first { $0.name == "Friday tidy up" }
        XCTAssertNotNil(saved)
        XCTAssertEqual(saved?.on, true)
        XCTAssertEqual(saved?.steps.map(\.tool), ["say"])
        XCTAssertEqual(r.match("friday tidy up")?.id, saved?.id)
        XCTAssertEqual(r.match("run my friday tidy up routine")?.id, saved?.id)
        // On disk, and in the same file as the routines from Settings.
        r.load()
        XCTAssertTrue(r.list.contains { $0.name == "Friday tidy up" })
        // A "say" lesson runs straight away.
        guard let one = r.match("friday tidy up") else { return XCTFail("not heard") }
        let ran = await r.run(one)
        XCTAssertTrue(ran.text.contains("Time to tidy"), ran.text)
        // The same words again are refused as a duplicate, not added twice.
        let again = await learn.heard("learn this: Friday tidy up = say Time to tidy")
        XCTAssertEqual(again?.text, "You already have a routine by that name, master.")
        XCTAssertEqual(r.list.filter { $0.name == "Friday tidy up" }.count, 1)
    }

    func testBadLessonChangesNothing() async {
        let before = r.list.map(\.id)
        let out = await learn.heard("learn this: Magic = do a backflip")
        XCTAssertTrue(out?.text.contains("do a backflip") == true, out?.text ?? "nil")
        XCTAssertEqual(r.list.map(\.id), before)
        let other = await learn.heard("what is the weather")
        XCTAssertNil(other)
    }

    func testListAndUnlearnUnknown() async {
        _ = await learn.heard("learn this: Friday tidy up = say Time to tidy")
        let listed = await learn.heard("what have you learned")
        XCTAssertTrue(listed?.text.contains("Friday tidy up") == true, listed?.text ?? "nil")
        let none = await learn.heard("unlearn Nothing here")
        XCTAssertEqual(none?.text, "I have no routine called “nothing here”, master.")
        XCTAssertNotNil(r.match("friday tidy up"))
    }

    func testUnlearnAsksAndKeepsOnNo() async throws {
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "sheets only show while the app is on screen")
        _ = await learn.heard("learn this: Friday tidy up = say Time to tidy")
        let task = Task { await learn.heard("unlearn Friday tidy up") }
        for _ in 0..<300 where a.consentPrompt == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(a.consentPrompt?.title, "Delete this routine?")
        if let sheet = a.consentPrompt { a.resolveConsent(false, requestID: sheet.id) }
        let kept = await task.value
        XCTAssertEqual(kept?.text, "I kept “Friday tidy up”, master.")
        XCTAssertNotNil(r.match("friday tidy up"))
    }

    func testATaughtActingStepStillAsks() async throws {
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "sheets only show while the app is on screen")
        _ = await learn.heard("learn this: Torch drill = flashlight on")
        guard let learned = r.match("torch drill") else { return XCTFail("not learned") }
        let task = Task { await r.run(learned) }
        for _ in 0..<300 where a.consentPrompt == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(a.consentPrompt?.title, "Turn on the flashlight?")
        if let sheet = a.consentPrompt { a.resolveConsent(false, requestID: sheet.id) }
        let out = await task.value
        XCTAssertTrue(out.text.contains("I didn't switch the flashlight"), out.text)
    }

    // MARK: review fixes (antigravity seq 45, Freecode seq 47)

    func testEqualsWinsAndTimesInNamesWork() {
        guard let l = lesson("learn this: 7:30 wake up = say hi") else { return }
        XCTAssertEqual(l.name, "7:30 wake up")
        XCTAssertEqual(l.steps.map(\.tool), ["say"])
        XCTAssertEqual(l.steps[0].args, ["text": "hi"])
        guard let c = lesson("learn this: Tea time: say put the kettle on") else { return }
        XCTAssertEqual(c.name, "Tea time")
        XCTAssertEqual(c.steps[0].args, ["text": "put the kettle on"])
    }

    func testMixedSeparatorsAndPunctuation() {
        // A comma step inside a semicolon piece is still a step.
        guard let d = lesson("learn this: Demo = say hi, flashlight on; say bye") else { return }
        XCTAssertEqual(d.steps.map(\.tool), ["say", "flashlight", "say"])
        XCTAssertEqual(d.steps[0].args, ["text": "hi"])
        XCTAssertEqual(d.steps[1].args, ["on": "true"])
        XCTAssertEqual(d.steps[2].args, ["text": "bye"])
        // Punctuation the owner will say or send is kept.
        XCTAssertEqual(LearnParser.step("say Are you sure?")?.args ?? [:], ["text": "Are you sure?"])
        XCTAssertEqual(LearnParser.step("say Time to tidy!")?.args ?? [:], ["text": "Time to tidy!"])
        XCTAssertEqual(LearnParser.step("text 07700900123 saying I am late!")?.args ?? [:], ["to": "07700900123", "body": "I am late!"])
        XCTAssertEqual(LearnParser.step("email sam@example.com about tea saying bring milk?")?.args ?? [:], ["to": "sam@example.com", "subject": "tea", "body": "bring milk?"])
        // A final . ! ? on a command is still fine.
        XCTAssertEqual(LearnParser.step("flashlight on.")?.args ?? [:], ["on": "true"])
        XCTAssertEqual(LearnParser.step("battery!")?.tool, "device_status")
        XCTAssertEqual(LearnParser.step("set an alarm for 7 am.")?.args ?? [:], ["time": "07:00", "ask": "no"])
    }

    func testThenAndCommasInsideWordsStayWhole() {
        let cases: [(String, String, String)] = [
            ("say Ready, then go", "say", "Ready, then go"),
            ("say tidy up then sleep", "say", "tidy up then sleep"),
            ("text Sam saying I will call then leave", "send_message", "I will call then leave")
        ]
        for (sentence, tool, words) in cases {
            let one = LearnParser.step(sentence)
            XCTAssertEqual(one?.tool, tool, sentence)
            XCTAssertEqual(one?.args["text"] ?? one?.args["body"] ?? "", words, sentence)
        }
        XCTAssertEqual(LearnParser.step("say a | b")?.args ?? [:], ["text": "a | b"])
        guard let l = lesson("learn this: Call = text Sam saying I will call then leave") else { return }
        XCTAssertEqual(l.steps.map(\.tool), ["send_message"])
        guard let m = lesson("learn this: Mixed = flashlight on, brightness 40") else { return }
        XCTAssertEqual(m.steps.map(\.tool), ["flashlight", "set_brightness"])
    }

    func testTypedScreenAcceptsBothForms() {
        XCTAssertEqual(LearnStore.command("Friday tidy up = say hi"), "learn this: Friday tidy up = say hi")
        XCTAssertEqual(LearnStore.command("learn this: Friday tidy up = say hi"), "learn this: Friday tidy up = say hi")
        XCTAssertEqual(LearnStore.command("Alfred, learn this: Friday tidy up = say hi"), "Alfred, learn this: Friday tidy up = say hi")
    }

    func testLockedPhoneRefusesTeachListAndUnlearn() async {
        let before = r.list.map(\.id)
        await DeviceLock.$assumed.withValue(true) { () -> Void in
            let teach = await learn.heard("learn this: Locked lesson = say hi")
            XCTAssertEqual(teach?.text, "Unlock your iPhone first, master, and then teach me.")
            let list = await learn.heard("what have you learned")
            XCTAssertEqual(list?.text, "Unlock your iPhone first, master, and I'll list them.")
            let un = await learn.heard("unlearn Good night")
            XCTAssertEqual(un?.text, "Unlock your iPhone first, master, and then I can forget a routine.")
        }
        XCTAssertEqual(r.list.map(\.id), before)
    }

    func testUnlearnAsksAndRemovesOnYes() async throws {
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "sheets only show while the app is on screen")
        _ = await learn.heard("learn this: Friday tidy up = say Time to tidy")
        let task = Task { await learn.heard("unlearn Friday tidy up") }
        for _ in 0..<300 where a.consentPrompt == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(a.consentPrompt?.title, "Delete this routine?")
        if let sheet = a.consentPrompt { a.resolveConsent(true, requestID: sheet.id) }
        let done = await task.value
        XCTAssertEqual(done?.text, "Forgotten “Friday tidy up”, master.")
        XCTAssertNil(r.match("friday tidy up"))
    }
}
