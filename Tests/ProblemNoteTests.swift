import XCTest
@testable import Jarvis

@MainActor final class ProblemNoteTests: XCTestCase {
    private let secrets = ["AIzaSyD-PlantedKey1234567890abcdefgh", "sk-ant-planted-0987654321", "jane.doe@example.com",
                           "+44 7700 900123", "07700900123", "the safe code is under the blue vase",
                           "see you at the usual table tonight", "Penelope Harrington", "17 Rosemary Lane Harrogate",
                           "/Users/penelope/Documents/diary.txt"]

    private func assertClean(_ note: String, file: StaticString = #filePath, line: UInt = #line) {
        for s in secrets { XCTAssertFalse(note.contains(s), s, file: file, line: line) }
        for part in ["AIza", "sk-ant", "@example", "900123", "Penelope", "penelope", "Rosemary", "blue vase", "usual table"] {
            XCTAssertFalse(note.contains(part), part, file: file, line: line)
        }
    }

    func testNothingPlantedInAnyStoreComesOut() async throws {
        let all = secrets.joined(separator: " ")
        let s = Settings.shared
        let old = (s.name, s.callMe, s.wakeWords, s.personality, s.model, s.baseURL, s.language, s.homeCity,
                   s.newsTopics, s.helpers, s.screenMode, s.approvalMode, s.voiceID)
        defer {
            (s.name, s.callMe, s.wakeWords, s.personality, s.model, s.baseURL, s.language, s.homeCity,
             s.newsTopics, s.helpers, s.screenMode, s.approvalMode, s.voiceID) = old
            MemoryStore.shared.clearAll(); MemoryStore.shared.clearHistory()
            try? FileManager.default.removeItem(at: CrashReports.shared.file)
        }
        (s.name, s.callMe, s.wakeWords, s.personality, s.baseURL, s.homeCity, s.newsTopics, s.voiceID) = (all, all, all, all, all, all, all, all)
        s.helpers = [Helper(name: all, about: all)]
        _ = MemoryStore.shared.remember(all)
        _ = MemoryStore.shared.saveNote(all)
        MemoryStore.shared.addTurn(all, all, outside: true)
        let key = Keychain.get("key.gemini")
        _ = Keychain.set("key.gemini", secrets[0])
        defer { _ = Keychain.set("key.gemini", key) }

        // The log file as a damaged or tampered one might be: free text where the fixed words belong.
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ultron")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = await ActionLogStore.shared.snapshot()   // whatever it still had to write is written
        let entries = secrets.map { ["id": UUID().uuidString, "time": "2026-12-20T10:00:00Z", "tool": $0, "outcome": "Failed", "code": $0] }
        try JSONSerialization.data(withJSONObject: entries).write(to: folder.appendingPathComponent("action-log.json"))

        for secret in secrets {
            (s.model, s.language, s.screenMode, s.approvalMode) = (secret, secret, secret, secret)
            CrashReports.shared.keep(CrashReport(kind: .crash, signal: 11, exception: 1, version: secret, date: Date(),
                                                 frames: [.init(binary: secret, offset: 42)]))
            let facts = await ProblemNote.full(log: ActionLogStore())
            XCTAssertFalse(facts.checks.isEmpty)
            XCTAssertEqual(facts.log.count, secrets.count)
            XCTAssertNotNil(facts.crash)
            let note = ProblemNote.text(facts)
            assertClean(note)
            XCTAssertTrue(note.contains("other +42"))
            XCTAssertTrue(note.contains("Last errors: unknown"))
            try FileManager.default.removeItem(at: CrashReports.shared.file)
        }
    }

    func testAModelTypedByHandIsNotShownButAListedOneIs() {
        var f = ProblemFacts()
        f.model = secrets[1]
        XCTAssertTrue(ProblemNote.text(f).contains("model typed by hand (not shown)"))
        assertClean(ProblemNote.text(f))
        f.model = "gemini-flash-latest"
        XCTAssertTrue(ProblemNote.text(f).contains("model gemini-flash-latest"))
    }

    func testEmptyStoresStillMakeANote() async {
        ActionLogStore.shared.clear()   // other tests in the same app have acted
        let keys = Provider.allCases.map { ("key." + $0.rawValue, Keychain.get("key." + $0.rawValue)) }
        for (account, _) in keys { _ = Keychain.set(account, "") }
        defer { for (account, key) in keys { _ = Keychain.set(account, key) } }
        let note = ProblemNote.text(await ProblemNote.gather())
        for part in ["(nothing added)", "Only free services: yes", "Google Gemini no", "Last errors: none", "Recent actions:\nnone", "Last crash:\nnone reported"] {
            XCTAssertTrue(note.contains(part), part)
        }
        XCTAssertFalse(note.contains("Self-check:"))
    }

    func testOwnWordsChecksAndActionsAreInItAsCodeAndTimeOnly() {
        var f = ProblemFacts()
        f.log = [ActionLogEntry(time: Date(), tool: "send_message", outcome: .failed, code: "open_failed")]
        f.checks = [(name: "Voice", state: "ready")]
        let note = ProblemNote.text(f, words: "  The timer never rang.  ")
        XCTAssertTrue(note.contains("What went wrong:\nThe timer never rang.\n"))
        XCTAssertTrue(note.contains("Voice: ready"))
        XCTAssertTrue(note.contains("Last errors: open_failed"))
        XCTAssertFalse(note.contains("send_message"))
        XCTAssertFalse(note.contains("Text message"))
    }

    func testTheNoteStaysShortEnough() {
        var f = ProblemFacts()
        f.log = (0..<300).map { _ in ActionLogEntry(tool: "set_timer", outcome: .failed, code: "ultron_unclassified") }
        f.checks = (0..<100).map { _ in (name: String(repeating: "n", count: 200), state: "ready") }
        f.crash = CrashReport(kind: .crash, version: "1.0", date: Date(), frames: Array(repeating: .init(binary: "Foundation", offset: 123_456), count: 200))
        let note = ProblemNote.text(f, words: String(repeating: "w", count: 20_000))
        XCTAssertTrue(note.count <= ProblemNote.maxLength)
        XCTAssertEqual(note.components(separatedBy: "Foundation +123456").count - 1, 25)
    }

    func testABrokenCrashFileIsIgnored() throws {
        let file = CrashReports.shared.file
        defer { try? FileManager.default.removeItem(at: file) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        for broken in ["", "not json", "{\"kind\":\"secret\"}", String(repeating: " ", count: 30_000)] {
            try Data(broken.utf8).write(to: file)
            XCTAssertNil(CrashReports.shared.last())
        }
        let new = CrashReport(kind: .crash, signal: 6, version: "1.0", date: Date(timeIntervalSince1970: 100), frames: [])
        CrashReports.shared.keep(new)
        XCTAssertEqual(CrashReports.shared.last(), new)
        CrashReports.shared.keep(CrashReport(kind: .hang, version: "1.0", date: Date(), frames: []))
        XCTAssertEqual(CrashReports.shared.last(), new)
    }

    func testTheCrashedStackIsReadInnermostFirst() {
        let json = """
        {"callStacks":[{"threadAttributed":false,"callStackRootFrames":[{"binaryName":"Idle","offsetIntoBinaryTextSegment":1}]},
        {"threadAttributed":true,"callStackRootFrames":[{"binaryName":"Jarvis","offsetIntoBinaryTextSegment":2,
        "subFrames":[{"binaryName":"Foundation","offsetIntoBinaryTextSegment":3}]}]}]}
        """
        XCTAssertEqual(CrashReport.frames(fromCallStackJSON: Data(json.utf8)),
                       [.init(binary: "Jarvis", offset: 2), .init(binary: "Foundation", offset: 3)])
        XCTAssertEqual(CrashReport.frames(fromCallStackJSON: Data("[]".utf8)), [])
    }

    func testAVeryDeepStackKeepsItsInnermostFrames() {
        let depth = 3_000
        // Callers first: a frame's own name can follow everything nested in it. Brackets in a name are not nesting.
        let tree = String(repeating: "{\"subFrames\":[", count: depth - 1) + "{\"binaryName\":\"x\",\"offsetIntoBinaryTextSegment\":0}"
            + (1..<depth).reversed().map { "],\"binaryName\":\"a\\\"}]\",\"offsetIntoBinaryTextSegment\":\($0)}" }.joined()
        let json = "{\"callStacks\":[{\"callStackRootFrames\":[\(tree)],\"threadAttributed\":true}]}"
        let frames = CrashReport.frames(fromCallStackJSON: Data(json.utf8))
        XCTAssertEqual(frames.count, CrashReport.maxFrames)
        XCTAssertEqual(frames.first, .init(binary: "a\"}]", offset: 1))
        XCTAssertEqual(frames.last, .init(binary: "a\"}]", offset: CrashReport.maxFrames))
    }

    func testItWaitsForAnOpenQuestion() async {
        let a = Assistant.shared
        let asked = Task { await a.requestConsent(title: "t", message: "m") }
        for _ in 0..<100 where a.consentPrompt == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNotNil(a.consentPrompt)
        let said = await a.answer("make a problem note", speak: false)
        XCTAssertEqual(said, "Answer my question first, master, then ask me again.")
        XCTAssertFalse(a.problemNoteAsked)
        a.resolveConsent(false)
        _ = await asked.value
    }

    func testTheChessShortcutDoesNotCallItARefusalUnderTheNote() async throws {
        let a = Assistant.shared, s = Settings.shared
        let old = (s.screenMode, s.approvalMode)
        (s.screenMode, s.approvalMode) = ("auto", "always")
        a.problemNoteOpen = true
        defer { a.problemNoteClosed(); (s.screenMode, s.approvalMode) = old }
        _ = try await FindCheckmateIntent().perform()
        let entry = await ActionLogStore.shared.snapshot().first
        XCTAssertEqual(entry?.code, "needs_approval")
    }

    func testOnlyTheWholeSentenceAsksForIt() async {
        let a = Assistant.shared
        defer { a.problemNoteAsked = false }
        let said = await a.answer("Alfred, make a problem note please", speak: false)
        XCTAssertEqual(said, "Here is the note, master. Nothing is sent unless you send it.")
        XCTAssertTrue(a.problemNoteAsked)
    }

    func testALockedPhoneDoesNotOpenIt() {
        DeviceLock.$assumed.withValue(true) {
            XCTAssertEqual(Assistant.shared.askForProblemNote(), "Unlock your iPhone, open Alfred, and ask me again, master.")
        }
        XCTAssertFalse(Assistant.shared.problemNoteAsked)
    }

    func testNoQuestionIsShownUnderTheNote() {
        let a = Assistant.shared
        XCTAssertTrue(a.canShowPrompt)
        a.problemNoteOpen = true
        XCTAssertFalse(a.canShowPrompt)
        a.problemNoteClosed()
        XCTAssertTrue(a.canShowPrompt)
    }
}
