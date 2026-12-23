import XCTest
@testable import Jarvis

/// A calendar that really changes, so what comes back can be compared with what was there.
private final class UndoCalendar: AgendaStore {
    var open: [AgendaItem] = []
    var finished: [AgendaItem] = []
    var writes = 0
    private var made = 0
    private func index(_ item: AgendaItem) -> Int? { open.firstIndex { $0.id == item.id && (item.kind == .reminder || $0.start == item.start) } }
    func allowed(_ kind: AgendaKind) async -> Bool { true }
    func items(_ kind: AgendaKind, from: Date, to: Date) async -> [AgendaItem] { open.filter { $0.kind == kind } }
    func reread(_ item: AgendaItem) async -> AgendaItem? { index(item).map { open[$0] } }
    func find(_ kind: AgendaKind, id: String) async -> AgendaItem? { open.first { $0.id == id } }
    func done(_ item: AgendaItem) async -> AgendaItem? { finished.first { $0.id == item.id } }
    func apply(_ edit: AgendaEdit, to item: AgendaItem, following: Bool) async throws {
        guard let n = index(item) else { throw CocoaError(.fileNoSuchFile) }
        writes += 1
        switch edit {
        case .complete: finished.append(open.remove(at: n))
        case .delete: open.remove(at: n)
        case .change(let new): open[n] = new
        }
    }
    func reopen(_ item: AgendaItem) async throws { writes += 1; open += finished.filter { $0.id == item.id }; finished.removeAll { $0.id == item.id } }
    func restore(_ old: AgendaItem, over current: AgendaItem) async throws { try await apply(.change(old), to: current, following: false) }
    func create(_ item: AgendaItem) async throws -> AgendaItem {
        writes += 1
        made += 1
        var new = item
        new.id = "again\(made)"
        open.append(new)
        return new
    }
}

private let day = Date(timeIntervalSince1970: 1_805_000_000)

private func event(_ id: String, _ title: String, hours: Double = 0, repeats: Bool = false) -> AgendaItem {
    AgendaItem(kind: .event, id: id, title: title, start: day.addingTimeInterval(hours * 3600), end: day.addingTimeInterval((hours + 1) * 3600),
               notes: "Bring the form", alarms: [AgendaAlarm(date: nil, offset: -900)], calendar: "Family", calendarID: "family", repeats: repeats)
}
private func reminder(_ id: String, _ title: String) -> AgendaItem {
    AgendaItem(kind: .reminder, id: id, title: title, start: day, notes: "Two pints", priority: 5, calendar: "Tasks", calendarID: "tasks")
}

@MainActor
final class UndoTests: XCTestCase {
    private let a = Assistant.shared
    private let undo = UndoStack.shared
    private var store = UndoCalendar()
    private var clock = day
    private var mode = ""
    private var facts: [Fact] = []
    private var levels = Personality.usual
    private var manner = ""
    private var timers: Data?
    private var notes = FileManager.default.temporaryDirectory

    override func setUp() async throws {
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "the gate only asks while the app is on screen")
        a.pilotOpen = false
        a.cancelCurrent()
        try? await Task.sleep(nanoseconds: 100_000_000)
        mode = Settings.shared.approvalMode
        (levels, manner) = (Settings.shared.levels, Settings.shared.mannerRaw)
        Settings.shared.approvalMode = "smart"
        facts = MemoryStore.shared.facts
        MemoryStore.shared.facts = []
        timers = UserDefaults.standard.data(forKey: "runningTimers")
        UserDefaults.standard.removeObject(forKey: "runningTimers")
        Tutor.shared.end()
        store = UndoCalendar()
        AgendaChanges.store = store
        AgendaChanges.now = { day.addingTimeInterval(-86_400) }
        AgendaHistory.records = []
        undo.clear()
        clock = Date()
        undo.now = { [unowned self] in self.clock }
        undo.canRing = { true }
        notes = FileManager.default.temporaryDirectory.appendingPathComponent("undo-\(UUID().uuidString).md")
        let file = notes
        undo.notesFile = { file }
    }

    override func tearDown() async throws {
        Settings.shared.approvalMode = mode
        (Settings.shared.levels, Settings.shared.mannerRaw) = (levels, manner)
        MemoryStore.shared.facts = facts
        MemoryStore.shared.save()
        UserDefaults.standard.set(timers, forKey: "runningTimers")
        Tutor.shared.end()
        AgendaChanges.store = EventKitAgenda()
        AgendaChanges.now = { Date() }
        AgendaHistory.records = []
        undo.clear()
        undo.now = { Date() }
        undo.canRing = { await FirstStart.shared.canNotify() }
        undo.notesFile = { Files.root.appendingPathComponent("Jarvis Notes.md") }
        try? FileManager.default.removeItem(at: notes)
        a.cancelCurrent()
    }

    /// Waits for the work, answering the sheet if one comes up.
    private func answering(_ answer: Bool = true, meanwhile: () -> Void = {}, _ work: @escaping @MainActor () async -> String) async -> (said: String, sheet: ConsentPrompt?) {
        var said: String?
        let task = Task { @MainActor in said = await work() }
        var tries = 0
        while said == nil && a.consentPrompt == nil && tries < 300 {
            tries += 1
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let sheet = a.consentPrompt
        if let sheet {
            meanwhile()
            a.resolveConsent(answer, requestID: sheet.id)
        }
        await task.value
        return (said ?? "", sheet)
    }

    private func say(_ words: String, _ answer: Bool = true, meanwhile: () -> Void = {}) async -> (said: String, sheet: ConsentPrompt?) {
        await answering(answer, meanwhile: meanwhile) { await self.a.answer(words, speak: false) }
    }

    private func tool(_ name: String, _ args: [String: Any]) async {
        _ = await answering { await Tools.run(name, args, env: ToolEnv(userText: "Please do it.")) }
    }

    func testWhatHeMadeIsRemovedOnlyAfterASheetThatNamesIt() async {
        store.open = [reminder("r", "Buy milk")]
        await undo.made(.reminder, id: "r")
        let no = await say("Undo that, please.", false)
        XCTAssertTrue(no.sheet?.title.contains("Buy milk") == true, no.said)
        XCTAssertTrue(no.said.contains("You didn't approve it"), no.said)
        XCTAssertEqual(store.writes, 0)
        let yes = await say("Alfred, undo")
        XCTAssertNotNil(yes.sheet)
        XCTAssertTrue(store.open.isEmpty, yes.said)
        let empty = await say("undo that")
        XCTAssertTrue(empty.said.contains("nothing to undo"), empty.said)
    }

    func testAChangeThenADeletionComeBackOneAtATimeExactly() async {
        let old = event("e", "Dentist")
        store.open = [old]
        await tool("change_event", ["find": "dentist", "place": "High Street"])
        await tool("delete_event", ["find": "dentist"])
        XCTAssertTrue(store.open.isEmpty)
        let first = await say("put it back")
        XCTAssertTrue(first.sheet?.title.hasPrefix("Bring back") == true, first.said)
        XCTAssertEqual(store.open.first?.location, "High Street")
        _ = await say("take that back")
        var back = old
        back.id = "again1"
        XCTAssertEqual(store.open, [back])
    }

    func testOnlyTheOneOccurrenceOfARepeatingEventGoesBack() async {
        let first = event("s", "Gym", repeats: true), next = event("s", "Gym", hours: 168, repeats: true)
        store.open = [first, next]
        let parts = AgendaChanges.calendar.dateComponents([.year, .month, .day], from: day)
        await tool("change_event", ["find": "gym", "day": String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!), "title": "Swim"])
        XCTAssertEqual(store.open.map(\.title), ["Swim", "Gym"])
        _ = await say("undo")
        XCTAssertEqual(store.open, [first, next])
        await undo.agenda(AgendaUndo(old: first, edit: .delete, following: true))
        let series = await say("undo")
        XCTAssertNil(series.sheet)
        XCTAssertTrue(series.said.contains("repeating series") && series.said.contains("can't be undone"), series.said)
    }

    func testAFinishedReminderIsOpenedAgain() async {
        let milk = reminder("r", "Buy milk")
        store.open = [milk]
        await tool("complete_reminder", ["find": "milk"])
        XCTAssertTrue(store.open.isEmpty)
        _ = await say("undo it")
        XCTAssertEqual(store.open, [milk])
    }

    func testWhatChangedSinceIsLeftAlone() async {
        store.open = [reminder("r", "Buy milk")]
        await undo.made(.reminder, id: "r")
        store.open[0].title = "Buy oat milk"
        let before = await say("undo that")
        XCTAssertNil(before.sheet)
        XCTAssertTrue(before.said.contains("changed since"), before.said)
        await undo.made(.reminder, id: "r")
        let during = await say("undo that", meanwhile: { self.store.open[0].notes = "One pint" })
        XCTAssertNotNil(during.sheet)
        XCTAssertTrue(during.said.contains("changed since"), during.said)
        XCTAssertEqual(store.writes, 0)
    }

    func testAfterHalfAnHourThereIsNothingAndOnlyFiveAreKept() async {
        store.open = [reminder("r", "Buy milk")]
        await undo.made(.reminder, id: "r")
        clock += 1799
        XCTAssertEqual(undo.offered, "I made the reminder “Buy milk”")
        clock += 1
        XCTAssertNil(undo.offered)
        let late = await say("undo that")
        XCTAssertNil(late.sheet)
        XCTAssertTrue(late.said.contains("nothing to undo"), late.said)
        for _ in 0..<7 { await undo.made(.reminder, id: "r") }
        XCTAssertEqual(undo.entries.count, 5)
    }

    func testOrdinarySentencesAreNotAnUndo() async {
        undo.keep(.made(reminder("r", "Buy milk")))
        for words in ["undo the top button in the picture", "how do I undo a knot", "put it back in the oven", "take that back to the shop",
                      "what can you undo in Photoshop", "undo my last commit"] {
            let line = await undo.heard(Assistant.nameless(words))
            XCTAssertNil(line, words)
        }
    }

    func testALockedPhoneNeitherNamesNorUndoes() async {
        store.open = [reminder("r", "Buy milk")]
        await undo.made(.reminder, id: "r")
        for words in ["what can you undo", "undo that"] {
            let line = await DeviceLock.$assumed.withValue(true) { await undo.heard(words) }
            XCTAssertEqual(line, DeviceLock.line)
        }
        XCTAssertEqual(store.writes, 0)
        XCTAssertEqual(undo.entries.count, 1)
    }

    func testWhatCannotBeUndoneIsNamedAndNothingOlderGoesUnannounced() async {
        store.open = [reminder("r", "Buy milk")]
        await undo.made(.reminder, id: "r")
        undo.opened("call")
        XCTAssertNil(undo.offered)
        let list = await say("What can you undo?")
        XCTAssertTrue(list.said.contains("a call, can't be undone") && list.said.contains("Buy milk"), list.said)
        let first = await say("undo that")
        XCTAssertNil(first.sheet)
        XCTAssertTrue(first.said.contains("a call, master, which can't be undone"), first.said)
        XCTAssertEqual(store.writes, 0)
        let second = await say("undo that")
        XCTAssertNotNil(second.sheet)
        for (name, what) in [("web_search", "a web question"), ("flashlight", "torch")] {
            undo.ran(name)
            let said = await say("undo").said
            XCTAssertTrue(said.contains(what), said)
        }
    }

    func testMemoriesAndNotesGoBackAsTheyWere() async {
        let memory = MemoryStore.shared
        _ = undo.memory { memory.remember("The spare key is under the blue pot") }
        let saved = memory.facts
        _ = undo.memory { memory.remember("Maya likes tulips") }
        _ = undo.memory { memory.delete([saved[0]]) }
        let forgotten = await say("undo")
        XCTAssertTrue(forgotten.sheet?.message.contains("blue pot") == true, forgotten.said)
        XCTAssertEqual(memory.facts.map(\.text), ["The spare key is under the blue pot", "Maya likes tulips"])
        _ = await say("undo")
        XCTAssertEqual(memory.facts, saved)

        undo.clear()
        func write(_ text: String) { try? text.write(to: notes, atomically: true, encoding: .utf8) }
        _ = undo.note("eggs") { write("- eggs\n") }
        _ = undo.note("ham") { write("- eggs\n- ham\n") }
        _ = await say("undo")
        XCTAssertEqual(try? String(contentsOf: notes, encoding: .utf8), "- eggs\n")
        _ = await say("undo")
        XCTAssertFalse(FileManager.default.fileExists(atPath: notes.path))
    }

    func testTimersAreCancelledOrStartedAgain() async {
        let end = Date().addingTimeInterval(600)
        let id = OfflineTimers.add(label: "Eggs", end: end)
        undo.keep(.rings(id: id, label: "Eggs", end: end, alarm: false))
        _ = await say("undo")
        XCTAssertTrue(OfflineTimers.running().isEmpty)

        let tea = OfflineTimers.Running(id: "timer-tea", label: "Tea", end: end)
        undo.keep(.stopped([tea]))
        undo.canRing = { false }
        let silent = await say("undo")
        XCTAssertTrue(silent.said.contains("would not ring"), silent.said)
        XCTAssertTrue(OfflineTimers.running().isEmpty)
        undo.canRing = { true }
        _ = await say("undo")
        XCTAssertEqual(OfflineTimers.running().map(\.id), [tea.id])
        XCTAssertEqual(OfflineTimers.running().first?.label, "Tea")
    }

    func testToneAndTutorModeChangedByVoiceGoBackWithoutASheet() async {
        Settings.shared.levels = Personality.usual
        Settings.shared.mannerRaw = Manner.mix.rawValue
        _ = await say("be more sarcastic")
        _ = await say("tutor mode")
        XCTAssertTrue(Tutor.shared.tutoring)
        let off = await say("undo that")
        XCTAssertNil(off.sheet)
        XCTAssertFalse(Tutor.shared.tutoring, off.said)
        let tone = await say("undo that")
        XCTAssertNil(tone.sheet)
        XCTAssertEqual(Settings.shared.levels, Personality.usual, tone.said)
        _ = await say("be more sarcastic")
        Settings.shared.setPersonality(Personality(1, 1, 1))
        let moved = await say("undo that")
        XCTAssertTrue(moved.said.contains("changed since"), moved.said)
        XCTAssertEqual(Settings.shared.levels, Personality(1, 1, 1))
    }
}
