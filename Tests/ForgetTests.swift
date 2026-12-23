import XCTest
@testable import Jarvis

/// Deleting, keeping and protecting what Alfred knows.
@MainActor final class ForgetTests: XCTestCase {
    private let mem = MemoryStore.shared
    private let kept = KeptQuestions.shared
    private static let reader = Files.reader, writer = Protect.writer, logWriting = ActionLogStore.shared.writing
    private var was = (keep: 0, approval: "smart", call: "", city: "")

    /// All tests share one app in the simulator: each starts empty and leaves nothing behind.
    override func setUp() async throws {
        _ = (Self.reader, Self.writer, Self.logWriting)
        let s = Settings.shared
        was = (s.keepDays, s.approvalMode, s.callMe, s.homeCity)
        (s.keepDays, s.approvalMode) = (0, "smart")
        await empty()
    }
    override func tearDown() async throws {
        (Files.reader, Protect.writer) = (Self.reader, Self.writer)
        await empty()
        let s = Settings.shared
        (s.keepDays, s.approvalMode, s.callMe, s.homeCity) = was
        ActionLogStore.shared.writing = Self.logWriting
    }
    private func empty() async {
        ActionLogStore.shared.writing = [.atomic]
        _ = await Forgetting.erase(keys: false, confirm: { true })
        _ = await ActionLogStore.shared.snapshot()
    }

    private func turn(_ u: String, _ date: Date) -> Turn { Turn(u: u, a: "Noted.", date: date, service: "gemini") }
    private func summary(_ text: String, _ from: Date?, _ to: Date?) -> Diary {
        Diary(text: text, period: "then", service: "gemini", from: from, to: to)
    }
    private func put(_ turns: [Turn], _ diary: [Diary] = [], facts: [Fact] = []) {
        Files.write("history.json", turns)
        Files.write("memory.json", MemoryFile(facts: facts, diary: diary))
        mem.reload()
    }
    /// Every file of the app's that holds the word.
    private func holding(_ word: String) -> [String] {
        let fm = FileManager.default
        let places = [Files.root, fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
                      fm.urls(for: .cachesDirectory, in: .userDomainMask)[0], fm.temporaryDirectory]
        return places.flatMap { (fm.enumerator(at: $0, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? [] }
            .filter { (try? String(contentsOf: $0, encoding: .utf8))?.contains(word) == true }.map(\.lastPathComponent).sorted()
    }
    private func bytes(_ name: String) -> Data? { try? Data(contentsOf: Files.root.appendingPathComponent(name)) }

    func testADeletedExchangeLeavesNoWordInAnyFile() {
        let now = Date(), day = 86400.0
        put([turn("my zebra is ill", now), turn("what time is it", now)],
            [summary("The zebra again.", now - 60, now + 60), summary("About boats.", now - 9 * day, now - 8 * day)])
        _ = kept.add("my zebra is ill")
        Assistant.shared.addLog("you", "my zebra is ill")
        XCTAssertFalse(holding("zebra").isEmpty)
        XCTAssertTrue(Forgetting.delete(Forgetting.exchanges([mem.turns[0]])))
        XCTAssertEqual(holding("zebra"), [])
        XCTAssertFalse(Assistant.shared.log.contains { $0.text.contains("zebra") })
        XCTAssertEqual(mem.turns.map(\.u), ["what time is it"])
        XCTAssertEqual(mem.diary.map(\.text), ["About boats."], "a summary of other days stays")
    }

    func testADayTakesItsExchangesAndSummaries() {
        let now = Date(), before = now - 3 * 86400
        put([turn("old", before), turn("new", now)], [summary("Old days.", before - 60, before), summary("Today.", now - 1, now)])
        Forgetting.delete(Forgetting.day(before))
        XCTAssertEqual(mem.turns.map(\.u), ["new"])
        XCTAssertEqual(mem.diary.map(\.text), ["Today."])
    }

    func testKeptForExactlyTheChosenTime() {
        let now = Date(timeIntervalSince1970: 1_800_000_000), week = 7.0 * 86400
        put([turn("just too old", now - week - 1), turn("exactly seven days", now - week), turn("clock was set back", now + week)],
            [summary("Spans the edge.", now - week - 1, now), summary("No date.", nil, nil), summary("Within.", now - week, now)])
        Settings.shared.keepDays = 0
        Forgetting.expire(now: now)
        XCTAssertEqual(mem.turns.count, 3, "until I delete them")
        Settings.shared.keepDays = 7
        Forgetting.expire(now: now)
        XCTAssertEqual(mem.turns.map(\.u), ["exactly seven days", "clock was set back"])
        XCTAssertEqual(mem.diary.map(\.text), ["Within."])
        XCTAssertEqual(Files.read("history.json", as: [Turn].self)?.count, 2)
        XCTAssertEqual(Forgetting.days(3), 0, "an unknown choice keeps everything")
        XCTAssertEqual(Forgetting.days(-7), 0)
    }

    func testAFileWithABrokenDateIsSetAsideNotOverwritten() throws {
        let text = #"[{"u":"walrus","a":"Noted.","date":"yesterday"}]"#
        try Data(text.utf8).write(to: Files.root.appendingPathComponent("history.json"))
        mem.reload()
        mem.addTurn("hello", "At once.", outside: false)
        XCTAssertEqual(bytes("history.damaged.json"), Data(text.utf8))
        XCTAssertEqual(mem.turns.map(\.u), ["hello"])
    }

    func testAnExchangeStaysWhileOnlyTheMemoriesCannotBeOpened() {
        put([], facts: [Fact(text: "Likes tea", date: Date())])
        try? FileManager.default.removeItem(at: Files.root.appendingPathComponent("history.json"))
        Files.reader = { url in
            if url.lastPathComponent == "memory.json" { throw CocoaError(.fileReadNoPermission) }
            return try Self.reader(url)
        }
        mem.reload()
        mem.addTurn("first", "Done.", outside: false)
        mem.addTurn("second", "Done.", outside: false)
        XCTAssertEqual(mem.turns.map(\.u), ["first", "second"])
        XCTAssertEqual(Files.read("history.json", as: [Turn].self)?.map(\.u), ["first", "second"])
    }

    func testAnOldSetAsideHistoryGoesWithTheRest() throws {
        let url = Files.root.appendingPathComponent("history.damaged.json"), now = Date()
        try Data("walrus".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now - 8 * 86400], ofItemAtPath: url.path)
        Forgetting.expire(now: now)
        XCTAssertNotNil(bytes("history.damaged.json"), "until I delete them")
        Settings.shared.keepDays = 30
        Forgetting.expire(now: now)
        XCTAssertNotNil(bytes("history.damaged.json"), "not old enough")
        Settings.shared.keepDays = 7
        Forgetting.expire(now: now)
        XCTAssertNil(bytes("history.damaged.json"))
    }

    func testANoteThatCouldNotBeWrittenIsNotCalledSaved() {
        Protect.writer = { _, _, _ in throw CocoaError(.fileWriteNoPermission) }
        XCTAssertFalse(mem.saveNote("buy milk").hasPrefix("Saved"))
    }

    func testAFileTheLockedIPhoneCannotReadIsNotTakenForEmpty() throws {
        put([turn("before", Date())], [summary("Earlier.", nil, nil)], facts: [Fact(text: "Likes tea", date: Date())])
        _ = mem.saveNote("first note")
        _ = kept.add("kept before")
        let names = ["history.json", "memory.json", "Jarvis Notes.md", "kept.json"]
        let disk = names.map(bytes)
        XCTAssertFalse(disk.contains(nil))

        Files.reader = { _ in throw CocoaError(.fileReadNoPermission) }
        // As after a start on a locked iPhone.
        mem.facts = []; mem.diary = []
        mem.reload(); kept.reload()
        XCTAssertTrue(mem.historyUnread && mem.memoryUnread)
        mem.addTurn("said while locked", "Done.", outside: false)
        XCTAssertTrue(mem.remember("The cat is Tom").contains("locked"))
        XCTAssertEqual(mem.saveNote("second note"), Forgetting.locked)
        _ = kept.add("kept while locked")
        XCTAssertFalse(Forgetting.delete(Forgettable(turns: mem.turns)))
        mem.save()
        XCTAssertEqual(names.map(bytes), disk, "not one byte was written")

        Files.reader = Self.reader
        mem.refresh(); kept.reload()
        XCTAssertEqual(Files.read("history.json", as: [Turn].self)?.map(\.u), ["before", "said while locked"])
        XCTAssertEqual(mem.facts.map(\.text), ["Likes tea"])
        XCTAssertEqual(mem.diary.map(\.text), ["Earlier."])
        XCTAssertEqual(kept.items.map(\.text).suffix(2), ["kept before", "kept while locked"])
    }

    func testEveryPrivateFileHasItsProtection() {
        var written: [String: Data.WritingOptions] = [:]
        Protect.writer = { data, url, options in written[url.lastPathComponent] = options; try data.write(to: url) }
        put([turn("a", Date())])
        _ = mem.saveNote("note")
        _ = kept.add("later")
        for name in ["history.json", "kept.json"] {
            XCTAssertEqual(written[name], [.atomic, .completeFileProtectionUntilFirstUserAuthentication], name)
        }
        XCTAssertEqual(written["memory.json"], [.atomic, .completeFileProtectionUnlessOpen])
        XCTAssertEqual(written["Jarvis Notes.md"], [.atomic, .completeFileProtection])
        XCTAssertEqual(Protect.kind(Files.root.appendingPathComponent("Reports/a.md")), .completeUnlessOpen)
        XCTAssertEqual(Protect.kind(Files.root.appendingPathComponent("Agents/a.md")), .complete)
        XCTAssertEqual(Protect.kind(Backup.work.appendingPathComponent("before/earlier.json")), .complete)
        XCTAssertEqual(Protect.kind(URL(fileURLWithPath: "/c/lines/x.audio")), .completeUntilFirstUserAuthentication)
        XCTAssertTrue(Self.logWriting.contains(.atomic))
        // Files from before get the class too.
        var changed: [String: FileProtectionType] = [:]
        Protect.apply { changed[$0.lastPathComponent] = $1 }
        XCTAssertEqual(changed["history.json"], .completeUntilFirstUserAuthentication)
        XCTAssertEqual(changed["Jarvis Notes.md"], .complete)
    }

    func testEraseEverythingAsksThenLeavesNothingPrivate() async throws {
        let s = Settings.shared
        put([turn("narwhal one", Date())], [summary("narwhal two", nil, nil)], facts: [Fact(text: "narwhal three", date: Date())])
        _ = mem.saveNote("narwhal four")
        _ = kept.add("narwhal five")
        _ = OfflineTimers.add(label: "narwhal six", end: Date() + 600)
        try Data("narwhal seven".utf8).write(to: Files.dir("Reports").appendingPathComponent("r.md"))
        try FileManager.default.createDirectory(at: Backup.work.appendingPathComponent("before"), withIntermediateDirectories: true)
        try Data("narwhal eight".utf8).write(to: Backup.work.appendingPathComponent("before/history.json"))
        (s.callMe, s.homeCity) = ("narwhal", "narwhal town")
        UndoStack.shared.keep(.rings(id: "x", label: "narwhal nine", end: Date() + 600, alarm: false))

        _ = await Forgetting.erase(keys: false, confirm: { false })
        XCTAssertEqual(mem.turns.count, 1, "not without the owner check")
        XCTAssertFalse(holding("narwhal").isEmpty)

        let said = await Forgetting.erase(keys: false, confirm: { true })
        XCTAssertEqual(said, "It is all erased, master.")
        XCTAssertEqual(holding("narwhal"), [])
        XCTAssertTrue(mem.turns.isEmpty && mem.facts.isEmpty && mem.diary.isEmpty && kept.items.isEmpty)
        XCTAssertTrue(OfflineTimers.running().isEmpty)
        XCTAssertTrue(UndoStack.shared.entries.isEmpty, "\"what can you undo\" would still say it")
        XCTAssertEqual([s.callMe, s.homeCity], ["", ""])
        _ = mem.remember("Likes tea")
        XCTAssertEqual(Files.read("memory.json", as: MemoryFile.self)?.facts.count, 1, "he still works")
    }

    func testWhichSentencesHeTakes() {
        XCTAssertEqual(Forgetting.request("what do you remember about me"), .list)
        XCTAssertEqual(Forgetting.request("forget today's conversation"), .today)
        XCTAssertEqual(Forgetting.request("forget what i said about the boat"), .about("the boat"))
        for other in ["don't forget what i said about the boat", "forget it", "what did i say about me", "forget what i said", "remember today's conversation"] {
            XCTAssertNil(Forgetting.request(other), other)
        }
        XCTAssertTrue(Forgetting.about("everything").isEmpty)
    }

    func testForgettingByVoiceShowsAndAsks() async throws {
        let a = Assistant.shared
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "the question is only asked while the app is on screen")
        a.cancelCurrent()
        put([turn("the walrus is mine", Date())], facts: [Fact(text: "Feeds a walrus", date: Date())])
        for yes in [false, true] {
            let run = Task { await a.answer("Forget what I said about walrus", speak: false) }
            for _ in 0..<200 where a.consentPrompt == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
            let shown = a.consentPrompt?.message ?? ""
            XCTAssertTrue(shown.contains("the walrus is mine") && shown.contains("Feeds a walrus"), shown)
            a.resolveConsent(yes)
            _ = await run.value
            XCTAssertEqual(mem.turns.isEmpty, yes)
            XCTAssertEqual(mem.facts.isEmpty, yes)
        }
        put([turn("a secret", Date())])
        let locked = await DeviceLock.$assumed.withValue(true) { await Forgetting.heard("what do you remember about me") }
        XCTAssertEqual(locked, DeviceLock.line)
    }
}
