import XCTest
@testable import Jarvis

/// What Alfred says about where things go, and what the screens do.
@MainActor
final class TextsAndScreensTests: XCTestCase {
    func testASheetNamesTheCloudVoiceInsteadOfSayingItStays() async {
        let s = Settings.shared, voice = s.voiceEngine, mode = s.approvalMode
        s.voiceEngine = "gemini"
        s.approvalMode = "always"
        defer { s.voiceEngine = voice; s.approvalMode = mode }
        let a = Assistant.shared
        let session = ToolSession()
        session.onPhone = true
        let run = Task { @MainActor in await Tools.run("list_reminders", [:], env: ToolEnv(userText: "read my reminders", session: session)) }
        for _ in 0..<200 where a.consentPrompt == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        let message = a.consentPrompt?.message ?? ""
        if let id = a.consentPrompt?.id { a.resolveConsent(false, requestID: id) }
        _ = await run.value
        XCTAssertTrue(message.contains("Google Gemini"), message)
        XCTAssertFalse(message.contains("stay on this iPhone"), message)
        XCTAssertEqual(Words.staysHere("It stays on this iPhone.", voice: ""), "It stays on this iPhone.")
    }

    func testMemoryFooterTellsTheTruthAboutSharing() {
        let on = Words.memoryFooter(sharing: true, voice: "")
        XCTAssertTrue(on.contains("AI service"), on)
        XCTAssertFalse(on.contains("stay privately"), on)
        XCTAssertTrue(Words.memoryFooter(sharing: false, voice: "").contains("stay privately"))
        XCTAssertTrue(Words.memoryFooter(sharing: false, voice: "elevenlabs").contains("ElevenLabs"))
    }

    func testClearingHistoryNamesTheCountAndTheSummaries() {
        XCTAssertTrue(Words.clearHistory(3).hasPrefix("3 exchanges"))
        XCTAssertTrue(Words.clearHistory(1).hasPrefix("1 exchange goes"))
        XCTAssertTrue(Words.clearHistory(3).contains("Summaries stay"))
    }

    func testASwipedMemoryIsNotNamedByUndo() async {
        let mem = MemoryStore.shared, facts = mem.facts
        UndoStack.shared.clear()
        defer { mem.facts = facts; mem.save(); UndoStack.shared.clear() }
        _ = UndoStack.shared.memory { mem.remember("my door code is 4411") }
        var said = await UndoStack.shared.heard("what can you undo") ?? ""
        XCTAssertTrue(said.contains("4411"), said)
        Forgetting.swiped(mem.facts.filter { $0.text.contains("4411") })
        XCTAssertFalse(mem.facts.contains { $0.text.contains("4411") })
        said = await UndoStack.shared.heard("what can you undo") ?? ""
        XCTAssertFalse(said.contains("4411"), said)
    }

    func testTheSecondAIGetsItsPriceRow() {
        let keys = SpendingSection.brains { $0 == .openrouter || $0 == .gemini }
        let rows = ModelChoice.priced(home: .gemini, homeModels: [], keys: keys, local: "", spare: "some/model:free")
        XCTAssertTrue(rows.contains { $0 == (.openrouter, "some/model:free") })
    }

    func testOneOfTheThingsToSayStartsTheTutor() {
        XCTAssertTrue(Words.sayings.contains { let t = Tutor(); _ = t.heard($0.lowercased()); return t.on })
    }

    func testAKeptQuestionAndARoutineBringAlfredsTabToTheFront() {
        let a = Assistant.shared, before = a.homeAsked, log = a.log
        defer { a.cancelCurrent(); a.log = log }
        a.askFromAnotherTab("stop")
        XCTAssertEqual(a.homeAsked, before + 1)
        Routines.shared.start(Routine(name: "evening test", steps: [], on: true))
        a.cancelCurrent()
        XCTAssertEqual(a.homeAsked, before + 2)
    }
}
