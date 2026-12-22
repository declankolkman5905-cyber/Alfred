import XCTest
@testable import Jarvis

/// Tutor mode and the quiz: what switches them, when they end, and that they change words only.
@MainActor
final class TutorTests: XCTestCase {
    private let start = Date()

    private func fresh(_ words: String) -> Tutor {
        let t = Tutor()
        _ = t.heard(words, at: start)
        return t
    }

    func testClearSentencesSwitchTutorModeOn() {
        for words in ["tutor mode", "turn on tutor mode", "start tutor mode", "tutor mode on", "can you help me learn this",
                      "teach me fractions", "teach me how to solve this"] {
            XCTAssertTrue(fresh(words).tutoring, words)
        }
    }

    func testOtherSentencesDoNot() {
        for words in ["my tutor is late", "teach him a lesson", "teach me a lesson", "teach me", "what is tutor mode",
                      "don't start tutor mode", "call my tutor", "set a reminder for tutor mode on friday",
                      "she will teach me french", "remind me to help me learn this", "i need a tutor", "tutor mode is silly",
                      "who can teach me to drive", "pop quiz me on monday was hard", "did the quiz go well", "help me move the sofa"] {
            XCTAssertFalse(fresh(words).on, words)
        }
    }

    func testSentencesThatSwitchItOff() {
        for words in ["stop tutoring", "just tell me", "tutor mode off", "turn off tutor mode", "end tutor mode"] {
            let t = fresh("tutor mode")
            _ = t.heard(words, at: start)
            XCTAssertFalse(t.on, words)
        }
        let t = fresh("tutor mode")
        _ = t.heard("just tell me about rome", at: start)
        XCTAssertTrue(t.tutoring)
    }

    func testOrdinaryWaysOfStopping() {
        for words in ["stop tutoring me", "stop tutoring me now", "stop the tutoring", "stop the tutor mode", "turn off the tutor mode",
                      "quit tutor mode", "stop teaching me"] {
            let t = fresh("tutor mode")
            _ = t.heard(words, at: start)
            XCTAssertFalse(t.on, words)
        }
        for words in ["stop the quiz", "stop quizzing me", "quit the quiz", "end this quiz", "cancel the quiz", "stop this quiz"] {
            let t = fresh("quiz me on rome")
            _ = t.heard(words, at: start)
            XCTAssertFalse(t.on, words)
        }
    }

    func testJustTellMeInAQuizKeepsTheQuiz() {
        let t = fresh("quiz me on rome")
        XCTAssertNil(t.heard("just tell me", at: start))
        XCTAssertTrue(t.quizzing)
    }

    func testCasualRequestsDoNotStartLessons() {
        for words in ["teach me something", "teach me something new", "teach me a joke", "teach me a new word"] {
            XCTAssertFalse(fresh(words).on, words)
        }
        XCTAssertTrue(fresh("teach me something about fractions").tutoring)
    }

    func testTheMarkHasALabelAndDisappears() {
        XCTAssertNil(Tutor().markLabel)
        let t = fresh("tutor mode")
        XCTAssertEqual(t.markLabel, "Tutor mode is on")
        _ = t.heard("quiz me on rome", at: start)
        XCTAssertEqual(t.markLabel, "The quiz is on")
        t.end()
        XCTAssertNil(t.markLabel)
    }

    func testTheBriefingIsNotAQuestionOfTheOwners() async throws {
        let a = Assistant.shared
        let last = UserDefaults.standard.string(forKey: "lastBriefing")
        defer { a.cancelCurrent(); Tutor.shared.end(); UserDefaults.standard.set(last, forKey: "lastBriefing") }
        _ = Tutor.shared.heard("tutor mode", at: Date() - 3500)
        a.runBriefing()
        try await Task.sleep(nanoseconds: 300_000_000)
        Tutor.shared.expire(at: Date() + 200)
        XCTAssertFalse(Tutor.shared.on, "the briefing restarted the hour")
        _ = Tutor.shared.heard("tutor mode")
        let session = ToolSession()
        session.appPrompt = true
        let asked = await prompt(session)
        XCTAssertFalse(asked.contains("TUTOR MODE"))
    }

    func testTheQuizStartsAndStops() {
        let t = fresh("quiz me on capitals")
        XCTAssertTrue(t.quizzing && t.note.hasPrefix("QUIZ"))
        t.answered("Right. Question two?")
        XCTAssertTrue(t.quizzing)
        t.answered("Four out of five. That ends the quiz.")
        XCTAssertFalse(t.on)
        _ = t.heard("quiz me about spain", at: start)
        XCTAssertNil(t.heard("stop the quiz", at: start), "the model gives the score")
        XCTAssertFalse(t.on)
    }

    func testItEndsAfterAnHourWithoutAQuestion() {
        let t = fresh("tutor mode")
        _ = t.heard("is it twelve", at: start + 3599)
        t.expire(at: start + 3599 + 3599)
        XCTAssertTrue(t.tutoring)
        t.expire(at: start + 3599 + 3600)
        XCTAssertFalse(t.on)
        let late = fresh("tutor mode")
        _ = late.heard("is it twelve", at: start + 3600)
        XCTAssertFalse(late.on, "a late question does not bring it back")
    }

    func testARestartStartsWithItOff() {
        _ = fresh("tutor mode")
        XCTAssertFalse(Tutor().on)
    }

    private func prompt(_ session: ToolSession) async -> String {
        await Agent.systemPrompt("hello", imageNote: "", extra: "", includePrivateContext: false, session: session)
    }

    func testTheNoteIsThereOnlyWhileItIsOnAndOnlyForTheOwnersQuestion() async {
        defer { Tutor.shared.end() }
        let before = await prompt(ToolSession())
        XCTAssertFalse(before.contains("TUTOR MODE"))
        _ = Tutor.shared.heard("tutor mode")
        let during = await prompt(ToolSession())
        XCTAssertTrue(during.contains("TUTOR MODE"))
        let job = ToolSession()
        job.background = true
        let inJob = await prompt(job)
        XCTAssertFalse(inJob.contains("TUTOR MODE"))
        Tutor.shared.end()
        let after = await prompt(ToolSession())
        XCTAssertFalse(after.contains("TUTOR MODE"))
    }

    func testTheOwnersWordsReachItThroughAlfred() async {
        let a = Assistant.shared
        defer { Tutor.shared.end() }
        let on = await a.answer("Alfred, tutor mode, please", speak: false)
        XCTAssertTrue(Tutor.shared.tutoring)
        XCTAssertEqual(on, "Tutor mode, master. What shall we work on?")
        _ = await a.answer("Stop tutoring.", speak: false)
        XCTAssertFalse(Tutor.shared.on)
    }

    func testAnActionWhileItIsOnStillAsks() async throws {
        let a = Assistant.shared
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "the gate only asks while the app is on screen")
        a.cancelCurrent()
        _ = Tutor.shared.heard("tutor mode")
        let memory = MemoryStore.shared
        memory.clearAll()
        _ = memory.remember("The locker is number twelve")
        defer { Tutor.shared.end(); memory.clearAll() }
        var steps = 0
        let run = Task {
            try await Agent.run("forget the locker", useHistory: false, session: ToolSession(),
                                route: [ModelChoice.Stop(service: .gemini, models: ["g"])], model: { _ in
                steps += 1
                return LLMReply(text: steps == 1 ? "" : "Kept.", calls: steps == 1 ? [ToolCall(id: "1", name: "forget", args: ["about": "locker"])] : [])
            })
        }
        for _ in 0..<200 where a.consentPrompt == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(a.consentPrompt?.title, "Delete saved memory?")
        a.resolveConsent(false)
        _ = try await run.value
        XCTAssertEqual(memory.matches("locker").count, 1)
    }
}
