import XCTest
@testable import Jarvis

@MainActor final class OfflineBrainTests: XCTestCase {
    /// Tuesday 22 December 2026, 15:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_797_951_600)
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private func read(_ s: String) -> OfflineIntent { OfflineParser.parse(s, now: now, calendar: calendar) }

    private func timer(_ minutes: Int) -> OfflineIntent { .tool("set_timer", ["minutes": "\(minutes)"]) }
    private func remind(_ title: String, _ due: String) -> OfflineIntent { .tool("create_reminder", ["title": title, "due": due]) }
    private func alarm(_ time: String) -> OfflineIntent { .tool("set_alarm", ["time": time]) }
    private func call(_ name: String) -> OfflineIntent { .contact(.call, name: name, body: "") }

    func testWhatDayItWasLooksBack() {
        let then = Date(timeIntervalSince1970: 1_798_027_200)   // December 23, 2026, noon UTC
        for (words, line) in [("what day was july 4", "July 4, 2026 was a Saturday, master."), ("what day was christmas", "December 25, 2025 was a Thursday, master."),
                              ("what day was february 29", "February 29, 2024 was a Thursday, master."), ("what day was july 4 1976", "July 4, 1976 was a Sunday, master."),
                              ("what day is july 4", "July 4, 2027 is a Sunday, master."), ("what day is christmas", "December 25, 2026 is a Friday, master.")] {
            XCTAssertEqual(OfflineParser.parse(words, now: then, calendar: calendar), .say(line), words)
        }
    }

    func testOneOfAUnitIsNotSeveral() {
        for (words, line) in [("100 cm to m", "That's 1 metre, master."), ("12 inches in feet", "That's 1 foot, master."), ("3 teaspoons to tablespoons", "That's 1 US tablespoon, master."),
                              ("8 fl oz to cups", "That's 1 US cup, master."), ("14 pounds to stone", "That's 1 stone, master."), ("33.8 f to c", "That's 1 degree Celsius, master."),
                              ("3 feet to yards", "That's 1 yard, master."), ("200 cm to m", "That's 2 metres, master.")] {
            XCTAssertEqual(read(words), .say(line), words)
        }
    }

    func testSentencesHeUnderstands() {
        let table: [(String, OfflineIntent)] = [
            ("set a timer for 5 minutes", timer(5)),
            ("Alfred, please set a timer for ten minutes.", timer(10)),
            ("set a 20 minute timer", timer(20)),
            ("start a timer for half an hour", timer(30)),
            ("set a timer for an hour and a half", timer(90)),
            ("set a timer for one and a half hours", timer(90)),
            ("set a timer for 1 hour and 30 minutes", timer(90)),
            ("timer twenty five minutes", timer(25)),
            ("set a timer for a quarter of an hour", timer(15)),
            ("set a timer for 8 minutes for pasta", .tool("set_timer", ["minutes": "8", "label": "pasta"])),
            ("cancel the timer", .cancelTimer(label: nil, all: false)),
            ("cancel all my timers", .cancelTimer(label: nil, all: true)),
            ("turn off every timer", .cancelTimer(label: nil, all: true)),
            ("stop the pasta timer", .cancelTimer(label: "pasta", all: false)),
            ("how long is left on my timer", .timeLeft),
            ("how much time is left?", .timeLeft),
            ("remind me to call mum at 5", remind("call mum", "2026-12-22T17:00")),
            ("remind me to call mum at 2", remind("call mum", "2026-12-23T02:00")),
            ("remind me to feed the cat at half past six tomorrow", remind("feed the cat", "2026-12-23T06:30")),
            ("remind me at quarter past 4 to leave", remind("leave", "2026-12-22T16:15")),
            ("remind me to stretch in ten minutes", remind("stretch", "2026-12-22T15:10")),
            ("remind me tomorrow at 9 am to water the plants", remind("water the plants", "2026-12-23T09:00")),
            ("remind me to buy bread and milk at 6 pm", remind("buy bread and milk", "2026-12-22T18:00")),
            ("set a reminder to pay the rent on friday at noon", remind("pay the rent", "2026-12-25T12:00")),
            ("remind me about the oven at quarter to 8 tonight please", remind("the oven", "2026-12-22T19:45")),
            ("set an alarm for 7 am", alarm("2026-12-23T07:00")),
            ("wake me up at 6:30 tomorrow", alarm("2026-12-23T06:30")),
            ("set an alarm for twenty to 9", alarm("2026-12-22T20:40")),
            ("what's on today", .agenda(tomorrow: false)),
            ("what's my agenda for tomorrow", .agenda(tomorrow: true)),
            ("read me my reminders", .reminders(all: true)),
            ("my reminders today", .reminders(all: false)),
            ("don't let me forget to lock up at 11 pm", remind("lock up", "2026-12-22T23:00")),
            ("set a half an hour timer", timer(30)),
            ("open spotify", .tool("open_app", ["name": "spotify"])),
            ("open the maps app", .tool("open_app", ["name": "maps"])),
            ("call mum", call("mum")),
            ("ring John Smith", call("John Smith")),
            ("facetime Sam", .contact(.facetime, name: "Sam", body: "")),
            ("call 07700 900123", call("07700 900123")),
            ("text mum saying I'll be late, thank you", .contact(.text, name: "mum", body: "I'll be late, thank you")),
            ("turn on the torch", .tool("flashlight", ["on": "true"])),
            ("turn the flashlight off", .tool("flashlight", ["on": "false"])),
            ("how much battery do I have left", .battery),
            ("what do you remember about me", .memories),
            ("remember that my sister is Maya", .tool("remember", ["fact": "my sister is Maya"])),
            ("flip a coin", .coin),
            ("roll two dice", .dice(count: 2, sides: 6)),
            ("repeat that", .repeatLast),
            ("help", .say(OfflineParser.help)),
            ("what time is it", .say("It's 3:00 PM, master.")),
            ("what's the date today", .say("It's Tuesday, December 22, 2026, master.")),
            ("what day of the week is the 4th of July 2027", .say("July 4, 2027 is a Sunday, master.")),
            ("how many days until christmas", .say("3 days until December 25, 2026, master.")),
            ("how many days until March 3", .say("71 days until March 3, 2027, master.")),
            ("how many days until 30 February", .say("There is no such date, master."))
        ]
        for (words, want) in table { XCTAssertEqual(read(words), want, words) }
    }

    func testSentencesThatMustDoNothing() {
        for words in ["what's the weather like", "who won the match last night", "tell me a joke", "set the table", "set a timer for later",
                      "how do I set a timer", "the timer was too loud", "call me an uber", "call it a day", "call mum and dad",
                      "text me the address later", "open the pod bay doors", "I should remind him", "when is my sister's birthday",
                      "what is the meaning of life", "what is 5", "what is 5 plus", "what is 2 plus plus 3", "what is apples plus pears",
                      "convert 5 pounds to dollars", "remember when we went to Rome", "cancel my subscription", "my battery drains fast",
                      "read the news", "send an email to Bob", "what time does the shop close", "how many days until the weekend",
                      "start the stopwatch", "can the torch be turned on by you", "I think the alarm is broken", "wake me when it's over",
                      "set a timer for 5 minutes, no don't", "555-1234"] {
            XCTAssertEqual(read(words), .unknown, words)
        }
        for words in ["don't set a timer", "do not call mum", "never remind me to jog at 5", "please don't turn on the torch"] {
            XCTAssertEqual(read(words), .nothing, words)
        }
        for words in ["set a timer for 5 minutes and call mum", "what time is it and what's the date", "open maps then flip a coin"] {
            XCTAssertEqual(read(words), .two, words)
        }
    }

    func testAsksBackWhenWhatOrWhenIsMissing() {
        XCTAssertEqual(read("remind me"), .ask("Remind you of what, master?", stem: "remind me to"))
        XCTAssertEqual(read("remind me at 5"), .ask("Remind you of what, master?", stem: "remind me at 5"))
        XCTAssertEqual(read("remind me to call mum"), .ask("When shall I remind you, master?", stem: "remind me to call mum"))
        XCTAssertEqual(read("remind me to call mum tomorrow"), .ask("When shall I remind you, master?", stem: "remind me to call mum tomorrow"))
        XCTAssertEqual(read("set a timer"), .ask("For how long, master?", stem: "set a timer for"))
        XCTAssertEqual(read("text mum"), .ask("What shall it say, master?", stem: "text mum saying"))
    }

    func testArithmeticIsExactAndRefusesNonsense() {
        let table = [("what is 0.1 plus 0.2", "That's 0.3, master."), ("what's 12 times 12", "That's 144, master."),
                     ("calculate (2 + 3) * 4 - 1", "That's 19, master."), ("what is one hundred divided by eight", "That's 12.5, master."),
                     ("what is 10 / 3", "That's about 3.333333, master."), ("what's 1,000 minus 1", "That's 999, master."),
                     ("what is 7 squared", "That's 49, master."), ("what is 5 divided by 0", "Nothing can be divided by zero, master."),
                     ("what is 999999999999999 times 999999999999999", "That number is too large for me, master."),
                     ("what is 15% of 80", "That's 12, master."), ("20 percent off 45", "That leaves 36, master."),
                     ("what percent of 80 is 20", "That's 25 percent, master."), ("add 20 percent to 50", "That makes 60, master."),
                     ("what's a 15 percent tip on 48", "The tip is 7.2, so 55.2 altogether, master."),
                     ("convert 5 miles to km", "That's 8.04672 kilometres, master."),
                     ("what is 100 f in celsius", "That's about 37.777778 degrees Celsius, master."),
                     ("20 celsius to fahrenheit", "That's 68 degrees Fahrenheit, master."),
                     ("how many feet in a mile", "That's 5280 feet, master."),
                     ("10 kg in pounds", "That's about 22.046226 pounds, master."),
                     ("convert 60 mph to km/h", "That's 96.56064 kilometres per hour, master."),
                     ("2 litres in ml", "That's 2000 millilitres, master."),
                     ("convert 5 miles to kilos", "I can't turn miles into kilograms, master.")]
        for (words, want) in table { XCTAssertEqual(read(words), .say(want), words) }
    }

    private func answer(_ words: String) async -> String { await Assistant.shared.answer(words, speak: false) }

    /// Runs `body` as if with no internet.
    private func offline(_ body: () async -> Void) async {
        let was = OfflineBrain.shared.offline
        OfflineBrain.shared.offline = { true }
        var allowed = PermissionAccess.phone
        allowed.askNotices = {}
        allowed.notices = { .granted }
        FirstStart.shared.access = allowed
        Assistant.shared.cancelCurrent()   // in the morning, his held offer to read the agenda
        for timer in OfflineTimers.running() { await OfflineTimers.cancel(timer) }   // of other tests in the same app
        await body()
        FirstStart.shared.access = .phone
        OfflineBrain.shared.offline = was
    }

    func testNotUsedWhileTheAIWorks() async throws {
        let was = OfflineBrain.shared.offline
        OfflineBrain.shared.offline = { false }
        let out = try await OfflineBrain.shared.turn("who wrote hamlet", photo: false) { AgentOutcome(text: "From the AI.", actions: []) }
        XCTAssertEqual(out.text, "From the AI.")
        // A fault that isn't the AI being out of reach stays what it was.
        do {
            _ = try await OfflineBrain.shared.turn("tell me a story", photo: false) { throw JarvisError(message: "Declined.") }
            XCTFail("the error was swallowed")
        } catch { XCTAssertEqual((error as? JarvisError)?.message, "Declined.") }
        let fallback = try await OfflineBrain.shared.turn("don't set a timer", photo: false) { throw LLM.httpError(429, "", "Google") }
        XCTAssertEqual(fallback.text, "Very good, master. I'll leave it.")
        OfflineBrain.shared.offline = was
    }

    func testEverydayThingsNeedNoAI() async throws {
        let brain = OfflineBrain.shared, was = brain.offline, tutor = Tutor.shared, before = (tutor.tutoring, tutor.quizzing)
        brain.offline = { false }
        defer { brain.offline = was; tutor.put(tutoring: before.0, quizzing: before.1) }
        tutor.end()
        func ask(_ words: String, photo: Bool = false) async throws -> String {
            try await brain.turn(words, photo: photo) { AgentOutcome(text: "From the AI.", actions: []) }.text
        }
        for (words, want) in [("what is 6 times 7", "That's 42, master."), ("what is 2 plus 2", "That's 4, master.")] {
            let said = try await ask(words)
            XCTAssertEqual(said, want)
        }
        let coin = try await ask("flip a coin")
        XCTAssertTrue(["Heads, master.", "Tails, master."].contains(coin), coin)
        for words in ["who wrote hamlet", "set a timer for 5 minutes and tell me a joke", "set a timer", "why is the sky blue"] {
            let said = try await ask(words)
            XCTAssertEqual(said, "From the AI.", words)
        }
        let pictured = try await ask("what is 6 times 7", photo: true)
        XCTAssertEqual(pictured, "From the AI.", "the picture is part of the question")
        tutor.put(tutoring: true, quizzing: false)
        let taughtSum = try await ask("what is 6 times 7")
        XCTAssertEqual(taughtSum, "From the AI.", "a pupil gets a hint, not the answer")
        tutor.put(tutoring: false, quizzing: true)
        let quizzed = try await ask("what is 6 times 7")
        XCTAssertEqual(quizzed, "From the AI.", "nor in a quiz")
    }

    func testOnALockedIPhoneHeGivesTheSentenceForSiri() async throws {
        let brain = OfflineBrain.shared, was = brain.offline, tutor = Tutor.shared, before = (tutor.tutoring, tutor.quizzing)
        brain.offline = { false }
        defer { brain.offline = was; tutor.put(tutoring: before.0, quizzing: before.1) }
        tutor.end()
        func ask(_ words: String, locked: Bool = true) async throws -> String {
            try await DeviceLock.$assumed.withValue(locked) {
                try await brain.turn(words, photo: false) { AgentOutcome(text: "From the AI.", actions: []) }.text
            }
        }
        for (words, song) in [("Play Sly and the Family Stone", "Sly and the Family Stone on Spotify"),
                              ("Alfred, play Everyday People on Spotify, please.", "Everyday People on Spotify"),
                              ("put on some jazz", "jazz on Spotify"), ("play Abbey Road on Apple Music", "Abbey Road on Apple Music")] {
            let said = try await ask(words)
            XCTAssertTrue(said.hasSuffix("Say: Hey Siri, play \(song)."), said)
            let open = try await ask(words, locked: false)
            XCTAssertEqual(open, "From the AI.", words)
        }
        for words in ["play a game of chess", "play the next song", "play it again", "who plays on Everyday People"] {
            let said = try await ask(words)
            XCTAssertEqual(said, "From the AI.", words)
        }
    }

    func testWithoutAKeyHeStillDoesSums() async {
        let said = await answer("what is 6 times 7")
        XCTAssertEqual(said, "That's 42, master.")
    }

    func testARefusedSheetMeansNothingHappens() async {
        let mode = Settings.shared.approvalMode, facts = MemoryStore.shared.facts
        Settings.shared.approvalMode = "always"
        await offline {
            for (words, title) in [("set a timer for 5 minutes", "Set this timer?"), ("remember that I like green tea", "Save this to memory?")] {
                let turn = Task { await self.answer(words) }
                // In the morning the held offer to read the agenda may come up first.
                for _ in 0..<600 where Assistant.shared.consentPrompt?.title != title {
                    if let other = Assistant.shared.consentPrompt { Assistant.shared.resolveConsent(false, requestID: other.id) }
                    try? await Task.sleep(nanoseconds: 5_000_000)
                }
                XCTAssertEqual(Assistant.shared.consentPrompt?.title, title)
                Assistant.shared.resolveConsent(false)
                let said = await turn.value
                XCTAssertTrue(said.contains("You didn't approve it"), said)
            }
        }
        XCTAssertEqual(OfflineTimers.running(), [])
        XCTAssertEqual(MemoryStore.shared.facts, facts)
        Settings.shared.approvalMode = mode
    }

    func testCancellingATimerAlwaysAsks() async {
        let mode = Settings.shared.approvalMode
        Settings.shared.approvalMode = "smart"
        await offline {
            let set = await self.answer("set a timer for 5 minutes")
            XCTAssertTrue(set.hasPrefix("Timer set"), set)
            XCTAssertEqual(OfflineTimers.running().count, 1)
            let left = await self.answer("how long is left")
            XCTAssertTrue(left.hasPrefix("Timer: "), left)
            for yes in [false, true] {
                let turn = Task { await self.answer("cancel the timer") }
                for _ in 0..<200 where Assistant.shared.consentPrompt == nil { try? await Task.sleep(nanoseconds: 5_000_000) }
                XCTAssertNotNil(Assistant.shared.consentPrompt)
                Assistant.shared.resolveConsent(yes)
                _ = await turn.value
                XCTAssertEqual(OfflineTimers.running().count, yes ? 0 : 1)
            }
        }
        Settings.shared.approvalMode = mode
    }

    func testTheAnswerToWhatHeAskedCompletesIt() async {
        await offline {
            let first = await self.answer("set a timer")
            XCTAssertEqual(first, "For how long, master?")
            let then = await self.answer("3 minutes")
            XCTAssertTrue(then.hasPrefix("Timer set"), then)
            // Only the very next words belong to the question.
            _ = await self.answer("set a timer")
            _ = await self.answer("flip a coin")
            let late = await self.answer("4 minutes")
            XCTAssertEqual(late, OfflineBrain.cannot)
            _ = await self.answer("remind me")
            let no = await self.answer("no")
            XCTAssertEqual(no, "Very good, master.")
        }
        XCTAssertEqual(OfflineTimers.running().count, 1)
        for timer in OfflineTimers.running() { await OfflineTimers.cancel(timer) }
    }

    func testKeptQuestionsOnlyOnYesAndAtMostTen() async {
        let kept = KeptQuestions.shared
        await offline {
            let said = await self.answer("who won the match")
            XCTAssertEqual(said, OfflineBrain.cannot)
            let no = await self.answer("no")
            XCTAssertEqual(no, "Very good, master.")
            _ = await self.answer("who won the match")
            _ = await self.answer("flip a coin")
            _ = await self.answer("yes")
            XCTAssertEqual(kept.items, [])
            _ = await self.answer("who won the match")
            let yes = await self.answer("yes please")
            XCTAssertEqual(yes, "Kept, master. You'll find it under Memory.")
        }
        XCTAssertEqual(kept.items.map(\.text), ["who won the match"])
        for i in 1...9 { XCTAssertTrue(kept.add("question \(i)")) }
        XCTAssertFalse(kept.add("one too many"))
        XCTAssertEqual(kept.items.count, 10)
        kept.remove(Set(kept.items.map(\.id)))
        XCTAssertEqual(kept.items, [])
    }

    func testALockedPhoneGivesAwayNothing() async {
        await offline {
            await DeviceLock.$assumed.withValue(true) {
                for words in ["what's on today", "read my reminders", "what do you remember about me", "call mum", "repeat that", "what did you keep"] {
                    let said = await self.answer(words)
                    XCTAssertTrue(said.lowercased().contains("unlock"), "\(words): \(said)")
                }
            }
        }
    }

    func testCallsAreStampedByTheSamePolicy() async {
        let mode = Settings.shared.approvalMode
        await offline {
            for (setting, preapproved) in [("smart", true), ("always", false)] {
                Settings.shared.approvalMode = setting
                let out = await OfflineBrain.shared.handle("call 07700 900123", problem: nil)
                XCTAssertEqual(out.actions.map(\.url.absoluteString), ["tel:07700900123"])
                XCTAssertEqual(out.actions.first?.preapproved, preapproved)
                XCTAssertEqual(out.text, "I have the call ready, master.")
            }
        }
        Settings.shared.approvalMode = mode
    }

    func testPicksOnlyAnUnmistakableNumber() {
        func pick(_ list: String) -> String? { OfflineBrain.number(in: list, for: "mum").number }
        XCTAssertEqual(pick("- Mum: home: 020 7946 0000, mobile: 07700 900123; email a@b.com"), "07700900123")
        XCTAssertEqual(pick("- Mum: home: 020 7946 0000"), "02079460000")
        XCTAssertNil(pick("- Mum: home: 020 7946 0000, work: 020 7946 0001"))
        XCTAssertNil(pick("- Mum: mobile: 07700 900123\n- Mum Jones: mobile: 07700 900124"))
        XCTAssertNil(pick("- Mum: no phone"))
    }

    func testTomorrowDropsOnlyTodaysEvents() {
        let list = "- Dec 22, 2026 at 5:00 PM to 6:00 PM: Today\n- Dec 23, 2026 at 9:00 AM to 10:00 AM: Dentist"
        XCTAssertEqual(OfflineBrain.onlyLater(list, today: "Dec 22, 2026"), "- Dec 23, 2026 at 9:00 AM to 10:00 AM: Dentist")
        XCTAssertEqual(OfflineBrain.onlyLater("I can't access that.", today: "Dec 22, 2026"), "I can't access that.")
    }

    func testADayApartFromTheTimeIsNotLost() {
        let table = [("remind me tomorrow to call mum at 5", remind("call mum", "2026-12-23T05:00")),
                     ("remind me on friday to pay the rent at 10", remind("pay the rent", "2026-12-25T10:00")),
                     ("remind me at 5 to call mum tomorrow", remind("call mum", "2026-12-23T05:00")),
                     ("remind me to call mum today at 2", .ask("When shall I remind you, master?", stem: "remind me to call mum"))]
        for (words, want) in table { XCTAssertEqual(read(words), want, words) }
        let cannot = OfflineIntent.say("I can't place that date on my own, master. Say today, tomorrow or a weekday, with the time.")
        for words in ["remind me to pay the rent next week at 9", "remind me to call mum on 25 december at 9",
                      "remind me to call mum on January 3 at 5 pm", "remind me to call mum the day after tomorrow at 5",
                      "remind me to call mum next week at 5"] {
            XCTAssertEqual(read(words), cannot, words)
        }
    }

    func testDontForgetAndNeverMindDoNotForbid() {
        XCTAssertEqual(read("don't forget to remind me to call mum at 5"), remind("call mum", "2026-12-22T17:00"))
        XCTAssertEqual(read("don't forget to set an alarm for 7 am"), alarm("2026-12-23T07:00"))
        XCTAssertEqual(read("never mind, set a timer for 5 minutes"), timer(5))
        XCTAssertEqual(read("don't forget that I'm allergic to nuts"), .unknown)
        XCTAssertEqual(read("don't forget to call mum"), .unknown)
    }

    func testMyIsNoPartOfAName() {
        XCTAssertEqual(read("call my mum"), call("mum"))
        XCTAssertEqual(read("ring my dad"), call("dad"))
    }

    func testBareWordsAreNoMemoryAndNoLength() {
        for words in ["remember that", "remember this", "remember it"] {
            XCTAssertEqual(read(words), .ask("Remember what, master?", stem: "remember that"), words)
        }
        XCTAssertEqual(read("set a timer for 5"), .ask("Minutes or hours, master?", stem: "set a timer for 5"))
    }

    func testDatesAreWrittenInGregorianYears() {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(OfflineParser.parse("remind me to stretch at 5", now: now, calendar: buddhist), remind("stretch", "2026-12-22T17:00"))
    }

    func testBackingOutMakesNothing() async {
        await offline {
            for words in ["forget it", "leave it", "cancel that"] {
                _ = await self.answer("remind me at 5")
                let said = await self.answer(words)
                XCTAssertEqual(said, "Very good, master.", words)
            }
        }
    }

    func testEveryWayOfSayingYesKeepsTheQuestion() async {
        let kept = KeptQuestions.shared
        await offline {
            for yes in ["sure", "yeah", "ok", "keep that"] {
                _ = await self.answer("who won the match")
                _ = await self.answer(yes)
                XCTAssertEqual(kept.items.map(\.text), ["who won the match"], yes)
                kept.remove(Set(kept.items.map(\.id)))
            }
            let bare = await self.answer("sure")
            XCTAssertEqual(bare, "Very good, master.")
        }
    }

    func testHisQuestionsCanBeAnsweredInSteps() async {
        let brain = OfflineBrain.shared, mode = Settings.shared.approvalMode
        Settings.shared.approvalMode = "smart"
        func turn(_ words: String) async -> AgentOutcome {
            if let line = brain.answerOffer(words) { return AgentOutcome(text: line, actions: []) }
            return await brain.handle(words, problem: nil)
        }
        for (first, then, want) in [("remind me", "buy milk", "When shall I remind you, master?"),
                                    ("remind me", "call mum", "When shall I remind you, master?"),
                                    ("text", "mum", "What shall it say, master?"),
                                    ("set a timer", "ten", "Minutes or hours, master?"),
                                    ("remind me to call mum", "tomorrow", "When shall I remind you, master?"),
                                    ("set an alarm", "tomorrow", "For what time, master?")] {
            _ = await turn(first)
            let out = await turn(then)
            XCTAssertEqual(out.text, want, then)
            XCTAssertEqual(out.actions.count, 0, then)
            _ = brain.answerOffer("no")
        }
        Settings.shared.approvalMode = mode
    }

    func testAMessageMayBeginWithDont() async {
        let brain = OfflineBrain.shared, mode = Settings.shared.approvalMode
        Settings.shared.approvalMode = "smart"
        _ = brain.answerOffer("text 07700 900123")
        _ = await brain.handle("text 07700 900123", problem: nil)
        XCTAssertNil(brain.answerOffer("don't wait up"))
        let out = await brain.handle("don't wait up", problem: nil)
        XCTAssertEqual(out.text, "Your message is ready, master. You press Send.")
        XCTAssertEqual(out.actions.count, 1)
        Settings.shared.approvalMode = mode
    }

    func testSheetsReadOnThePhoneNameNoCompany() async {
        let mode = Settings.shared.approvalMode
        Settings.shared.approvalMode = "always"
        await offline {
            for words in ["how much battery", "call mum", "read my reminders", "what's on today"] {
                let turn = Task { await self.answer(words) }
                for _ in 0..<200 where Assistant.shared.consentPrompt == nil { try? await Task.sleep(nanoseconds: 5_000_000) }
                let message = Assistant.shared.consentPrompt?.message ?? ""
                XCTAssertTrue(message.contains("on this iPhone"), "\(words): \(message)")
                Assistant.shared.resolveConsent(false)
                _ = await turn.value
            }
        }
        Settings.shared.approvalMode = mode
    }

    func testAShortcutAlarmSaysItsTime() async {
        let mode = Settings.shared.approvalMode, helpers = Settings.shared.helpers
        Settings.shared.approvalMode = "smart"
        Settings.shared.helpers = [Helper(name: "Set alarm", about: "")]
        let out = await OfflineBrain.shared.handle("wake me at 7 pm", problem: nil)
        XCTAssertTrue(out.text.contains("7:00"), out.text)
        Settings.shared.helpers = helpers
        Settings.shared.approvalMode = mode
    }

    func testAKeptQuestionStaysUntilAServiceAnswers() async throws {
        let brain = OfflineBrain.shared, kept = KeptQuestions.shared, was = OfflineBrain.shared.offline
        XCTAssertTrue(kept.add("who won"))
        brain.offline = { true }
        _ = try await brain.turn("who won", photo: false) { AgentOutcome(text: "", actions: []) }
        XCTAssertEqual(kept.items.map(\.text), ["who won"])
        brain.offline = { false }
        _ = try await brain.turn("who won", photo: false) { AgentOutcome(text: "City.", actions: [], service: .gemini) }
        XCTAssertEqual(kept.items, [])
        brain.offline = was
    }
}
