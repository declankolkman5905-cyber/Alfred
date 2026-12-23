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
}
