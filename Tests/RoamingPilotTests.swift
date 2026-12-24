import AVFoundation
import Combine
import UltronKit
import XCTest
@testable import Jarvis

/// start_pilot while the owner is in another app: asked aloud, started without a sheet.
@MainActor final class RoamingPilotTests: XCTestCase {
    private let a = Assistant.shared
    private var lines: [AVSpeechUtterance] = []
    private var asked: [String] { lines.map(\.speechString) }
    private var was = ("", "", "")

    override func setUp() async throws {
        let s = Settings.shared
        was = (s.approvalMode, s.voiceEngine, s.screenMode)
        (s.approvalMode, s.voiceEngine, s.screenMode) = ("smart", "system", "auto")
        a.pilotOpen = false
        a.cancelCurrent()
        a.voice.speaker = { [weak self] in self?.lines.append($0) }
    }

    override func tearDown() async throws {
        a.roamingPilot?.stop()
        a.cancelCurrent()
        a.voice.speaker = nil
        AppAway.assumed = nil
        (Settings.shared.approvalMode, Settings.shared.voiceEngine, Settings.shared.screenMode) = was
    }

    private func until(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), what)
    }

    /// As after a spoken request: a line ends and the microphone waits.
    private func spokenTurn() async {
        a.voice.speak("go") {}
        a.voice.speechSynthesizer(AVSpeechSynthesizer(), didFinish: lines.last!)
        await until("busy") { a.voice.mode == .busy }
    }

    private func away<T>(_ share: ShareState = .live(still: 0), _ body: () async -> T) async -> T {
        AppAway.assumed = true
        defer { AppAway.assumed = nil }
        return await SharedScreen.$assumed.withValue(share, operation: body)
    }

    private final class Box { var out: String? }
    private func start(_ goal: String = "chess", env: ToolEnv? = nil) -> Box {
        let box = Box(), env = env ?? ToolEnv(userText: "help me here")
        Task { box.out = await Tools.run("start_pilot", ["goal": goal], env: env) }
        return box
    }

    private func question(_ goal: String = "chess") async -> Box {
        await spokenTurn()
        let box = start(goal)
        await until("asked") { a.consentPrompt != nil }
        return box
    }

    func testASpokenYesStartsTheRunWithoutASheet() async {
        await away {
            await spokenTurn()
            let env = ToolEnv(userText: "help me here")
            let box = start(env: env)
            await until("asked") { a.consentPrompt != nil }
            XCTAssertEqual(asked.last, "Shall I look at your screen, master, and help with: chess? Yes or no?")
            a.voice.onCommand?("yes")
            await until("answered") { box.out != nil }
            XCTAssertEqual(a.roamingPilot?.waiting, true)
            XCTAssertTrue(a.pilot === a.roamingPilot)
            XCTAssertEqual(env.sideEffectCount, 1)
            XCTAssertNil(a.pilotRequest)
        }
    }

    func testNoStartsNothing() async {
        await away {
            let box = await question()
            a.voice.onCommand?("no")
            await until("answered") { box.out != nil }
            XCTAssertNil(a.roamingPilot)
        }
    }

    func testSilenceTwiceIsNo() async {
        await away {
            let box = await question()
            a.voice.onSilence?()
            XCTAssertNotNil(a.consentPrompt, "asked once more")
            a.voice.onSilence?()
            await until("answered") { box.out != nil }
            XCTAssertNil(a.consentPrompt)
            XCTAssertNil(a.roamingPilot)
        }
    }

    func testTwoUnclearAnswersAreNo() async {
        await away {
            let box = await question()
            a.voice.onCommand?("what is it")
            XCTAssertNotNil(a.consentPrompt, "asked once more")
            a.voice.onCommand?("maybe later")
            await until("answered") { box.out != nil }
            XCTAssertNil(a.consentPrompt)
            XCTAssertNil(a.roamingPilot)
        }
    }

    func testNoMicrophoneAfterTheQuestionIsNo() async {
        a.voice.stop()
        a.voice.microphone = false
        defer { a.voice.microphone = true }
        await away {
            let box = await question()
            a.voice.speechSynthesizer(AVSpeechSynthesizer(), didFinish: lines.last!)
            await until("answered") { box.out != nil }
            XCTAssertNil(a.roamingPilot)
        }
    }

    func testAYesToALockedPhoneIsNo() async {
        await away {
            let box = await question()
            DeviceLock.$assumed.withValue(true) { a.voice.onCommand?("yes") }
            await until("answered") { box.out != nil }
            XCTAssertNil(a.roamingPilot)
        }
    }

    func testALockedPhoneIsNotEvenAsked() async {
        await away {
            await spokenTurn()
            let out = await DeviceLock.$assumed.withValue(true) { await Tools.run("start_pilot", ["goal": "chess"], env: ToolEnv(userText: "help")) }
            XCTAssertTrue(out.hasPrefix("I can only open the pilot while you are looking at me"), out)
            XCTAssertEqual(asked, ["go"])
        }
    }

    // MARK: "Alfred, pilot"

    func testTheWordPilot() {
        for (words, want) in [("Alfred, pilot", ""), ("pilot this please", ""), ("start the pilot", ""), ("Take over here.", ""), ("tap for me", ""),
                              ("Pilot and play the next song", "play the next song"), ("pilot my screen to find a cafe", "find a cafe")] {
            XCTAssertEqual(PilotWords.goal(Assistant.nameless(words)), want, words)
        }
        for words in ["the pilot light is out", "stop the pilot", "who was the pilot", "pilot season", "what does a pilot earn", "take over the world and win"] {
            XCTAssertNil(PilotWords.goal(Assistant.nameless(words)), words)
        }
        XCTAssertTrue(PilotWords.opening(allowed: true, helper: true).contains("Say stop"))
        for (allowed, helper) in [(false, false), (false, true), (true, false)] { XCTAssertTrue(PilotWords.opening(allowed: allowed, helper: helper).contains("you tap")) }
    }

    func testPilotAloneAsksWhatToDoAndThenBegins() async {
        await away {
            await spokenTurn()
            a.voice.onCommand?("Alfred, pilot")
            await until("asked") { asked.last == "What shall I do here, master?" }
            XCTAssertNil(a.roamingPilot)
            a.voice.speechSynthesizer(AVSpeechSynthesizer(), didFinish: lines.last!)
            await until("waiting for the goal") { a.waitsForGoal }
            a.voice.onCommand?("play the next song")
            await until("begun") { a.roamingPilot != nil }
            XCTAssertEqual(a.roamingPilot?.goal, "play the next song")
            XCTAssertNil(a.consentPrompt, "the command was the yes")
        }
    }

    func testNeverMindBeginsNothing() async {
        await away {
            await spokenTurn()
            a.voice.onCommand?("pilot")
            await until("asked") { asked.last == "What shall I do here, master?" }
            a.voice.speechSynthesizer(AVSpeechSynthesizer(), didFinish: lines.last!)
            await until("waiting for the goal") { a.waitsForGoal }
            a.voice.onCommand?("never mind")
            await until("dropped") { !a.waitsForGoal }
            try? await Task.sleep(nanoseconds: 300_000_000)
            XCTAssertNil(a.roamingPilot)
        }
    }

    func testPilotBeginsNothingWithoutTheScreenOrOnALockedPhone() async {
        await away(.ended) {
            await spokenTurn()
            a.voice.onCommand?("pilot and play the next song")
            await until("told") { asked.last?.hasPrefix("I can't see your screen yet") == true }
            XCTAssertNil(a.roamingPilot)
        }
        a.cancelCurrent()   // his first line is over
        await away {
            await spokenTurn()
            DeviceLock.$assumed.withValue(true) { a.pilotByWord("play the next song") }
            await until("told") { asked.last == DeviceLock.line }
            XCTAssertNil(a.roamingPilot)
        }
    }

    func testWhoWantsToBeAskedEveryTimeStillIs() async {
        await away {
            Settings.shared.approvalMode = "always"
            await spokenTurn()
            a.voice.onCommand?("pilot and play the next song")
            await until("asked") { a.consentPrompt != nil }
            XCTAssertNil(a.roamingPilot)
            a.voice.onCommand?("no")
            await until("answered") { asked.last == "Very good, master. I'll leave it." }
            XCTAssertNil(a.roamingPilot)
        }
        a.cancelCurrent()
        await away {
            await spokenTurn()
            a.voice.onCommand?("pilot and play the next song")
            await until("asked again") { a.consentPrompt != nil }
            a.voice.onCommand?("yes")
            await until("begun") { a.roamingPilot != nil }
        }
    }

    func testStopBeforeHeBeginsWins() async {
        await away {
            await spokenTurn()
            a.voice.onCommand?("pilot and play the next song")
            a.voice.onCommand?("stop")
            try? await Task.sleep(nanoseconds: 400_000_000)
            XCTAssertNil(a.roamingPilot)
        }
    }

    func testPilotSaidInAlfredGetsTheSharingGoingWithoutABlockingPage() async {
        AppAway.assumed = false
        for (state, opens) in [(ShareState.ended, 1), (.live(still: 0), 0)] {
            let before = a.sharingSheet
            await SharedScreen.$assumed.withValue(state) {
                await spokenTurn()
                a.voice.onCommand?("pilot")
                await until("told") { asked.last?.contains("pilot there") == true }
            }
            XCTAssertEqual(a.sharingSheet, before + opens)
            XCTAssertNil(a.pilotRequest, "an open page would refuse the word in the other app")
            a.stopSharing()
            a.cancelCurrent()
        }
        await SharedScreen.$assumed.withValue(.ended) {
            await spokenTurn()
            a.voice.onCommand?("pilot and play the next song")
            await until("told") { asked.last?.hasPrefix("Start the sharing") == true }
        }
        XCTAssertEqual(a.pilotRequest, PilotRequest(goal: "play the next song", sharesFirst: true))
        a.pilotRequest = nil
    }

    // MARK: "Alfred", said while looking at him

    private func called(_ name: String = "alfred") {
        a.voice.wakeWord = name
        a.voice.onWake?()
    }

    func testHisNameOpensTheSharingSheetAndPoursTeaWithoutABriefing() async {
        let s = Settings.shared, was = (s.teaGreeting, s.shareOnName)
        defer { (s.teaGreeting, s.shareOnName) = was; a.stopSharing() }
        (s.teaGreeting, s.shareOnName) = (true, true)
        AppAway.assumed = false
        await SharedScreen.$assumed.withValue(.ended) {
            await spokenTurn()
            let before = a.sharingSheet
            called()
            a.voice.onSilence?()
            await until("tea") { asked.last == "Master, how about some tea?" }
            XCTAssertEqual(a.sharingSheet, before + 1)
            a.voice.speechSynthesizer(AVSpeechSynthesizer(), didFinish: lines.last!)
            await until("listening") { a.phase == .listening }
            XCTAssertEqual(asked.last, "Master, how about some tea?", "no briefing")
            XCTAssertNil(a.consentPrompt)
        }
    }

    func testARequestAfterHisNameIsAnsweredBeforeTheSheetOpens() async {
        let s = Settings.shared, was = (s.teaGreeting, s.shareOnName)
        defer { (s.teaGreeting, s.shareOnName) = was; a.stopSharing() }
        (s.teaGreeting, s.shareOnName) = (true, true)
        AppAway.assumed = false
        await SharedScreen.$assumed.withValue(.ended) {
            await spokenTurn()
            let before = a.sharingSheet, spoken = lines.count
            called()
            a.voice.onCommand?("what time is it")
            XCTAssertEqual(a.sharingSheet, before)
            var ended = spoken
            for _ in 0..<500 where a.sharingSheet == before {
                if lines.count > ended {
                    ended = lines.count
                    a.voice.utteranceEnded(lines.last!)   // at once: the assumed share does not reach another queue
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertEqual(a.sharingSheet, before + 1)
            XCTAssertGreaterThan(ended, spoken, "the answer came first")
            XCTAssertFalse(asked.dropFirst(spoken).contains("Master, how about some tea?"), "tea is for the name alone")
        }
    }

    func testHisNameLeavesTheSheetClosed() async {
        let s = Settings.shared, was = (s.teaGreeting, s.shareOnName)
        defer { (s.teaGreeting, s.shareOnName) = was }
        s.teaGreeting = true
        for (why, state, away, on, name, locked) in [("switched off", ShareState.ended, false, false, "alfred", false), ("in another app", .ended, true, true, "alfred", false),
                                                     ("already sharing", .live(still: 0), false, true, "alfred", false), ("another name", .ended, false, true, "jarvis", false),
                                                     ("locked", .ended, false, true, "alfred", true)] {
            AppAway.assumed = away
            s.shareOnName = on
            let before = a.sharingSheet
            await SharedScreen.$assumed.withValue(state) {
                await spokenTurn()
                DeviceLock.$assumed.withValue(locked) {
                    called(name)
                    a.voice.onSilence?()
                }
            }
            XCTAssertEqual(a.sharingSheet, before, why)
            a.cancelCurrent()
        }
    }

    func testWithSharingOffTodaysMessageComesBack() async {
        await away(.ended) {
            await spokenTurn()
            let out = await Tools.run("start_pilot", ["goal": "chess"], env: ToolEnv(userText: "help"))
            XCTAssertTrue(out.hasPrefix("I can only open the pilot while you are looking at me"), out)
            XCTAssertEqual(asked, ["go"])
        }
    }

    func testOutsideContentThatNeedsFaceIDIsNotAskedAloud() async {
        await away {
            await spokenTurn()
            let env = ToolEnv(userText: "help")
            env.sawOutsideContent = true
            let out = await Tools.run("start_pilot", ["goal": "chess"], env: env)
            XCTAssertTrue(out.hasPrefix("I can only open the pilot while you are looking at me"), out)
            XCTAssertEqual(asked, ["go"])
        }
    }

    func testTheQuestionCarriesTheGoalCutToOneLineAndTheRunGetsNoMore() async {
        let goal = "move\nthe  knight " + String(repeating: "x", count: 200)
        let heard = String(("move the knight " + String(repeating: "x", count: 200)).prefix(120))
        await away {
            let box = await question(goal)
            XCTAssertEqual(asked.last, "Shall I look at your screen, master, and help with: \(heard)? Yes or no?")
            a.voice.onCommand?("yes")
            await until("answered") { box.out != nil }
            XCTAssertEqual(a.roamingPilot?.goal, heard)
        }
    }

    func testStopEndsARunStartedAloudAndASecondOneIsRefused() async {
        await away {
            XCTAssertTrue(a.startRoaming(goal: "chess"))
            let run = a.roamingPilot
            let out = await Tools.run("start_pilot", ["goal": "again"], env: ToolEnv(userText: "help"))
            XCTAssertEqual(out, "The pilot is already open.")
            XCTAssertFalse(a.startRoaming(goal: "again"))
            _ = await a.answer("Alfred, stop", speak: false)
            XCTAssertEqual(run?.waiting, false)
            XCTAssertNil(a.roamingPilot)
        }
        let stops: [(String, () -> Void)] = [("Lock Screen", { LockButler.stop(self.a) }), ("sharing ended", { self.a.stopSharing() }),
                                             ("floating window", { FloatingButler.shared.onStop() })]
        FloatingLink.start()
        for (what, stop) in stops {
            XCTAssertTrue(a.startRoaming(goal: "chess"), what)
            stop()
            XCTAssertNil(a.roamingPilot, what)
        }
    }

    func testComingBackShowsTheRunThatIsGoing() {
        a.startRoaming(goal: "chess")
        a.pilotRequest = nil
        a.appBecameActive()
        XCTAssertTrue(a.pilotRequest?.adopted === a.roamingPilot)
        XCTAssertEqual(a.pilotRequest?.goal, "chess")
        a.pilotRequest = nil
    }

    func testTheRunWaitsForTheReplyBeforeItBegins() async {
        a.startRoaming(goal: "chess")
        let run = a.roamingPilot!
        a.voice.speak("The pilot is starting.") {}
        XCTAssertFalse(a.mayBegin(run))
        XCTAssertTrue(a.mayBegin(PilotController()))
        a.voice.hush()
    }

    // MARK: what the first review found

    func testAClosedRunDoesNotOpenItsSheetAgain() {
        a.startRoaming(goal: "chess")
        a.pilotRequest = nil
        a.pilotBegan()
        a.pilotEnded()
        XCTAssertNil(a.roamingPilot)
        XCTAssertNil(a.pilotRequest)
    }

    func testAYesTappedBackInAlfredOpensTheRunsSheet() async {
        await away {
            let box = await question()
            var shown: PilotController?
            let watch = a.$pilotRequest.sink { if let run = $0?.adopted { shown = run } }
            AppAway.assumed = false
            a.resolveConsent(true)
            await until("answered") { box.out != nil }
            XCTAssertNotNil(shown)
            XCTAssertTrue(shown === a.pilot)
            watch.cancel()
            a.pilotRequest = nil
        }
    }

    func testHeWaitsForAPictureFromAfterTheTap() async {
        let tap = Date()
        var looks = 0
        await PilotController.waitForPicture(after: tap, limit: 3, isStopped: { false }) {
            looks += 1
            return looks < 3 ? tap.addingTimeInterval(-1) : tap.addingTimeInterval(1)
        }
        XCTAssertEqual(looks, 3)
        looks = 0
        await PilotController.waitForPicture(after: tap, limit: 3, isStopped: { looks > 0 }) { looks += 1; return nil }
        XCTAssertEqual(looks, 1, "stop ends the waiting")
        let started = Date()
        await PilotController.waitForPicture(after: tap, limit: 0.3, isStopped: { false }) { nil }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    // MARK: the end while the owner is in another app

    func testTheEndIsToldInFixedWordsToAnOwnerWhoIsAwayAndDidNotStopHim() {
        func told(_ result: PilotOutcome, stopped: Bool = false, away: Bool = true) -> String? {
            PilotController.farewell(result, stopped: stopped, away: away)
        }
        XCTAssertEqual(told(.done(summary: "Rex owes 20 dollars")), "I've finished, master.")
        for early in [PilotOutcome.stepCap, .declined, .refused(reason: "Pay 20 dollars to Rex"), .failed(reason: "no picture")] {
            XCTAssertEqual(told(early), "I had to stop, master. Open me to see why.")
        }
        XCTAssertNil(told(.stopped))
        XCTAssertNil(told(.stepCap, stopped: true))
        XCTAssertNil(told(.done(summary: ""), away: false))
    }

    func testWhyHeStoppedWaitsInTheConversation() async {
        await away {
            let run = PilotController(), before = a.log.count
            XCTAssertEqual(run.lastWord(.done(summary: "x")), "I've finished, master.")
            XCTAssertEqual(a.log.count, before)
            XCTAssertEqual(run.lastWord(.stepCap), "I had to stop, master. Open me to see why.")
            XCTAssertEqual(a.log.count, before + 1)
            XCTAssertEqual(a.log.last?.text, "Stopped after \(PilotRun.stepLimit) steps without finishing.")
            if a.log.count > before { a.log.removeLast() }
        }
    }

    func testARunThatWaitsEndsWhenTheSharingEndsButNotForACall() async {
        await away(.noPicture) {
            XCTAssertTrue(a.startRoaming(goal: "chess"))
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            XCTAssertEqual(a.roamingPilot?.waiting, true, "a phone call only interrupts the picture")
            a.roamingPilot?.stop()
        }
        await away(.ended) {
            XCTAssertTrue(a.startRoaming(goal: "chess"))
            let run = a.roamingPilot!
            await until("ended") { !run.waiting }
            XCTAssertNil(a.roamingPilot)
            XCTAssertEqual(run.outcome, ShareState.ended.line)
        }
    }

    func testEveryRunEndingHasTheRightDeckState() {
        XCTAssertEqual(PilotController.ending(for: .done(summary: "Done"), stopped: false), .finished)
        XCTAssertEqual(PilotController.ending(for: .stopped, stopped: false), .stopped)
        XCTAssertEqual(PilotController.ending(for: .declined, stopped: false), .stopped)
        XCTAssertEqual(PilotController.ending(for: .stepCap, stopped: false), .failed)
        XCTAssertEqual(PilotController.ending(for: .refused(reason: "blocked"), stopped: false), .failed)
        XCTAssertEqual(PilotController.ending(for: .failed(reason: "no screen"), stopped: false), .failed)
        XCTAssertEqual(PilotController.ending(for: .failed(reason: "x"), stopped: true), .stopped, "Stop wins")
        XCTAssertEqual(PilotController.ending(for: .done(summary: "x"), stopped: true), .stopped, "Stop wins")
    }
}
