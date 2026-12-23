import XCTest
@testable import Jarvis

private final class StandInAgenda: AgendaStore {
    var list: [AgendaItem] = []
    var reads = 0
    var applied: [(edit: AgendaEdit, id: String, following: Bool)] = []
    func allowed(_ kind: AgendaKind) async -> Bool { true }
    func items(_ kind: AgendaKind, from: Date, to: Date) async -> [AgendaItem] {
        reads += 1
        return list.filter { $0.kind == kind && (kind == .reminder || ($0.start! < to && $0.end! >= from)) }
    }
    func reread(_ item: AgendaItem) async -> AgendaItem? { list.first { $0.id == item.id && $0.start == item.start } }
    func apply(_ edit: AgendaEdit, to item: AgendaItem, following: Bool) async throws -> AgendaItem? { applied.append((edit, item.id, following)); return nil }
}

private let london: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/London")!
    return c
}()

private func at(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, year: Int = 2027) -> Date {
    london.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

private func event(_ id: String, _ title: String, _ start: Date, _ end: Date, allDay: Bool = false) -> AgendaItem {
    AgendaItem(kind: .event, id: id, title: title, start: start, end: end, allDay: allDay, calendar: "Home", calendarID: "home")
}

private func reminder(_ id: String, _ title: String, _ due: Date?) -> AgendaItem {
    AgendaItem(kind: .reminder, id: id, title: title, start: due, calendar: "Tasks", calendarID: "tasks")
}

@MainActor
final class AgendaChangesTests: XCTestCase {
    private let a = Assistant.shared
    private var store = StandInAgenda()
    private var mode = ""

    override func setUp() async throws {
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "the gate only asks while the app is on screen")
        a.pilotOpen = false
        a.cancelCurrent()
        try? await Task.sleep(nanoseconds: 100_000_000)
        mode = Settings.shared.approvalMode
        Settings.shared.approvalMode = "smart"
        store = StandInAgenda()
        AgendaChanges.store = store
        AgendaChanges.device = { london }
        AgendaChanges.now = { at(3, 22, 9) }
        AgendaHistory.records = []
    }

    override func tearDown() async throws {
        Settings.shared.approvalMode = mode
        AgendaChanges.store = EventKitAgenda()
        AgendaChanges.device = { .current }
        AgendaChanges.now = { Date() }
        AgendaHistory.records = []
        a.cancelCurrent()
    }

    /// Runs a tool and answers its sheet, if one comes up.
    private func run(_ tool: String, _ args: [String: Any], answer: Bool = true, all: Bool = false,
                     env: ToolEnv? = nil, meanwhile: () -> Void = {}) async -> (said: String, sheet: ConsentPrompt?) {
        let env = env ?? ToolEnv(userText: "Please do it.")
        var said: String?
        let task = Task { @MainActor in said = await Tools.run(tool, args, env: env) }
        var tries = 0
        while said == nil && a.consentPrompt == nil && tries < 300 {
            tries += 1
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let sheet = a.consentPrompt
        if let sheet {
            meanwhile()
            if all { sheet.choice?.on = true }
            a.resolveConsent(answer, requestID: sheet.id)
        }
        await task.value
        return (said ?? "", sheet)
    }

    private func changedItem() -> AgendaItem? {
        guard case .change(let new)? = store.applied.last?.edit else { return nil }
        return new
    }

    func testTwoDentistsAreAskedAboutAndNeverGuessed() async {
        store.list = [event("1", "Dentist", at(3, 24, 10), at(3, 24, 11)), event("2", "Dentist's bill", at(3, 26, 15), at(3, 26, 16))]
        let (said, sheet) = await run("delete_event", ["find": "the dentist"])
        XCTAssertNil(sheet)
        XCTAssertTrue(said.contains("Which one, master?"), said)
        XCTAssertTrue(said.contains("Wednesday 24 March 2027, 10:00 AM to 11:00 AM"), said)
        XCTAssertTrue(said.contains("Friday 26 March 2027, 3:00 PM"), said)
        XCTAssertTrue(store.applied.isEmpty)
        _ = await run("delete_event", ["find": "dentist", "day": "2027-03-26"])
        XCTAssertEqual(store.applied.map { $0.id }, ["2"])
    }

    func testAtMostFourAreNamedAndNoneOffersTheNearest() async {
        store.list = (1...6).map { event("\($0)", "Gym", at(3, 22 + $0, 7), at(3, 22 + $0, 8)) }
        let many = await run("delete_event", ["find": "gym"]).said
        XCTAssertEqual(many.components(separatedBy: "Gym,").count - 1, 4, many)
        let none = await run("delete_event", ["find": "gym", "day": "2027-03-30"]).said
        XCTAssertTrue(none.contains("I can't find that event"), none)
        XCTAssertTrue(none.contains("The nearest is Gym, Sunday 28 March"), none)
        XCTAssertNil(a.consentPrompt)
        XCTAssertTrue(store.applied.isEmpty)
    }

    func testDeleteAlwaysAsksAndARefusalChangesNothing() async {
        store.list = [event("1", "Dentist", at(3, 24, 10), at(3, 24, 11))]
        let (said, sheet) = await run("delete_event", ["find": "dentist"], answer: false)
        let shown = sheet?.message ?? ""
        for part in ["Dentist", "Wednesday 24 March 2027", "10:00 AM to 11:00 AM", "Calendar: Home"] { XCTAssertTrue(shown.contains(part), part) }
        XCTAssertTrue(said.contains("You didn't approve it"), said)
        XCTAssertTrue(store.applied.isEmpty)
        XCTAssertTrue(AgendaHistory.records.isEmpty)
        store.list = [reminder("r", "Buy milk", nil)]
        let other = await run("delete_reminder", ["find": "milk"], answer: false)
        XCTAssertNotNil(other.sheet)
        XCTAssertTrue(store.applied.isEmpty)
    }

    func testAChangeShowsOldAndNewAndKeepsARecord() async {
        let old = event("1", "Dentist", at(3, 24, 10), at(3, 24, 11))
        store.list = [old]
        let (said, sheet) = await run("change_event", ["find": "dentist", "start": "2027-03-26"])
        let shown = sheet?.message ?? ""
        XCTAssertTrue(shown.contains("Wednesday 24 March 2027"), shown)
        XCTAssertTrue(shown.contains("After:\nTitle: Dentist\nDay: Friday 26 March 2027\nTime: 10:00 AM to 11:00 AM"), shown)
        XCTAssertEqual(changedItem()?.start, at(3, 26, 10))
        XCTAssertEqual(AgendaHistory.records.first?.old, old)
        XCTAssertTrue(said.contains("I've changed it"), said)
    }

    func testAnItemThatChangedOrWentWhileAskingIsLeftAlone() async {
        let old = event("1", "Dentist", at(3, 24, 10), at(3, 24, 11))
        for later in [[event("1", "Dentist, moved room", at(3, 24, 10), at(3, 24, 11))], []] {
            store.list = [old]
            let said = await run("delete_event", ["find": "dentist"], meanwhile: { self.store.list = later }).said
            XCTAssertTrue(said.contains("changed or gone"), said)
        }
        XCTAssertTrue(store.applied.isEmpty)
        XCTAssertTrue(AgendaHistory.records.isEmpty)
    }

    func testAReadOnlyCalendarGetsAPlainSentenceAndNoSheet() async {
        var item = event("1", "Bank holiday", at(3, 26), at(3, 26, 23, 59), allDay: true)
        item.calendar = "UK Holidays"
        item.canChange = false
        store.list = [item]
        let (said, sheet) = await run("delete_event", ["find": "bank holiday"])
        XCTAssertNil(sheet)
        XCTAssertTrue(said.contains("UK Holidays, which I can only read"), said)
        XCTAssertTrue(store.applied.isEmpty)
    }

    func testARepeatingEventChangesOnlyThisOneUnlessTheSwitchIsOn() async {
        var item = event("1", "Standup", at(3, 24, 9), at(3, 24, 10))
        item.repeats = true
        store.list = [item]
        let (_, sheet) = await run("delete_event", ["find": "standup"])
        XCTAssertNotNil(sheet?.choice)
        XCTAssertEqual(store.applied.last?.following, false)
        _ = await run("delete_event", ["find": "standup"], all: true)
        XCTAssertEqual(store.applied.last?.following, true)
    }

    func testARepeatingReminderIsNotDeletedAsASeriesUnlessTheSwitchIsOn() async {
        var item = reminder("r", "Water plants", at(3, 24, 9))
        item.repeats = true
        store.list = [item]
        let said = await run("delete_reminder", ["find": "plants"]).said
        XCTAssertTrue(said.contains("use the Reminders app"), said)
        XCTAssertTrue(store.applied.isEmpty)
        _ = await run("delete_reminder", ["find": "plants"], all: true)
        XCTAssertEqual(store.applied.last?.following, true)
    }

    func testFinishingRunsAtOnceButAsksWhenEveryTimeIsSet() async {
        store.list = [reminder("r", "Buy milk", nil)]
        let quick = await run("complete_reminder", ["find": "milk"])
        XCTAssertNil(quick.sheet)
        XCTAssertEqual(store.applied.last?.edit, .complete)
        Settings.shared.approvalMode = "always"
        store.applied = []
        let asked = await run("complete_reminder", ["find": "milk"], answer: false)
        XCTAssertNotNil(asked.sheet)
        XCTAssertTrue(store.applied.isEmpty)
    }

    func testALockedIPhoneReadsNothing() async {
        store.list = [reminder("r", "Buy milk", nil)]
        for tool in AgendaChanges.names {
            let env = ToolEnv(userText: "Delete the milk reminder.")
            env.session.locked = true
            let (said, sheet) = await run(tool, ["find": "milk", "title": "x"], env: env)
            XCTAssertNil(sheet, tool)
            XCTAssertTrue(said.contains("locked"), said)
        }
        XCTAssertEqual(store.reads, 0)
        XCTAssertTrue(store.applied.isEmpty)
    }

    func testChangesAreNeverSilentAndOutsideContentNeedsTheOwnerCheck() {
        for tool in ["change_reminder", "delete_reminder", "change_event", "delete_event"] {
            for mode in ["smart", "always"] {
                XCTAssertEqual(ConsentPolicy.decide(tool, OriginFacts(), mode: mode), .ask, tool)
                XCTAssertEqual(ConsentPolicy.decide(tool, OriginFacts(background: true), mode: mode), .askWithOwnerCheck, tool)
            }
        }
        XCTAssertEqual(ConsentPolicy.decide("complete_reminder", OriginFacts(), mode: "smart"), .run)
        XCTAssertEqual(ConsentPolicy.decide("complete_reminder", OriginFacts(outsideContent: true), mode: "smart"), .askWithOwnerCheck)
        for tool in AgendaChanges.names {
            XCTAssertTrue(Tools.specs.contains { $0.name == tool }, tool)
            XCTAssertNotEqual(ActionLog.toolName(tool), ActionLog.toolName("unknown"), tool)
        }
    }

    func testOnlyClearTimesAreUnderstood() {
        for bad in ["5", "friday", "2027-02-30", "25:00", "13pm", "2027-03-26T24:00", "2027-03-26T10:00Z"] {
            XCTAssertNil(AgendaWhen.parse(bad, london), bad)
        }
        XCTAssertEqual(AgendaWhen.parse("5 pm", london), AgendaWhen(hour: 17))
        XCTAssertEqual(AgendaWhen.parse("12:30 a.m.", london), AgendaWhen(hour: 0, minute: 30))
        XCTAssertEqual(AgendaWhen.parse("2027-03-26", london), AgendaWhen(day: at(3, 26)))
    }

    private func changed(_ old: AgendaItem, date: String = "", end: String = "") -> AgendaItem? {
        AgendaRules.changed(old, title: "", date: AgendaWhen.parse(date, london), end: AgendaWhen.parse(end, london), place: "", london)
    }

    func testMovingKeepsTheTimeOrTheDay() {
        let old = event("1", "Dentist", at(3, 24, 10, 30), at(3, 24, 11, 15))
        // The clocks go forward on 28 March 2027: the wall time stays.
        XCTAssertEqual(changed(old, date: "2027-03-28")?.start, at(3, 28, 10, 30))
        XCTAssertEqual(changed(old, date: "2027-03-28")?.end, at(3, 28, 11, 15))
        XCTAssertEqual(changed(old, date: "17:00")?.start, at(3, 24, 17))
        XCTAssertEqual(changed(old, date: "17:00")?.end, at(3, 24, 17, 45))
        XCTAssertNil(changed(old, end: "2027-03-23"))
        let task = reminder("r", "Call the bank", at(3, 24, 16))
        XCTAssertEqual(changed(task, date: "2027-03-28")?.start, at(3, 28, 16))
        XCTAssertEqual(changed(task, date: "17:00")?.start, at(3, 24, 17))
        let dayOnly = AgendaItem(kind: .reminder, id: "d", title: "Tax", start: at(3, 24), allDay: true)
        XCTAssertEqual(changed(dayOnly, date: "2027-03-26")?.allDay, true)
        XCTAssertEqual(changed(dayOnly, date: "09:00")?.allDay, false)
    }

    func testAllDayStaysAllDayAndMidnightIsCrossed() {
        let trip = event("1", "Trip", at(3, 24), at(3, 25, 23, 59), allDay: true)
        let moved = changed(trip, date: "2027-03-27")
        XCTAssertEqual(moved?.allDay, true)
        XCTAssertEqual(moved?.start, at(3, 27))
        XCTAssertEqual(moved?.end, at(3, 28, 23, 59))
        let timed = changed(trip, date: "14:00")
        XCTAssertEqual(timed?.allDay, false)
        XCTAssertEqual(timed?.end, at(3, 24, 15))
        let late = event("2", "Party", at(3, 24, 23), at(3, 25, 1))
        XCTAssertEqual(changed(late, date: "2027-03-26")?.end, at(3, 27, 1))
        XCTAssertEqual(changed(late, end: "00:30")?.end, at(3, 25, 0, 30))
    }

    func testAWholeTitleInsideALongerOneCanBePicked() async {
        store.list = [reminder("1", "Buy milk", nil), reminder("2", "Buy milk for Mum", nil)]
        let (said, sheet) = await run("delete_reminder", ["find": "buy milk"])
        XCTAssertNotNil(sheet, said)
        XCTAssertEqual(store.applied.map { $0.id }, ["1"])
    }

    func testTheCalendarTellsTwoAlikeApart() async {
        var work = event("2", "Gym", at(3, 24, 7), at(3, 24, 8))
        work.calendar = "Work"
        store.list = [event("1", "Gym", at(3, 24, 7), at(3, 24, 8)), work]
        let said = await run("delete_event", ["find": "gym"]).said
        XCTAssertTrue(said.contains("in Work"), said)
        _ = await run("delete_event", ["find": "gym", "calendar": "work"])
        XCTAssertEqual(store.applied.map { $0.id }, ["2"])
    }

    func testIdenticalOnesAreSaidToBeAlike() async {
        store.list = [reminder("1", "Call Bob", nil), reminder("2", "Call Bob", nil)]
        let (said, sheet) = await run("delete_reminder", ["find": "call bob"])
        XCTAssertNil(sheet)
        XCTAssertTrue(said.contains("2 alike"), said)
        XCTAssertTrue(said.contains("Reminders app"), said)
        XCTAssertTrue(store.applied.isEmpty)
    }

    func testABuddhistCalendarPhoneStillGetsTheRightYear() async {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = london.timeZone
        AgendaChanges.device = { buddhist }
        store.list = [event("1", "Dentist", at(3, 24, 10), at(3, 24, 11))]
        let (_, sheet) = await run("change_event", ["find": "dentist", "start": "2027-03-26"])
        XCTAssertEqual(changedItem()?.start, at(3, 26, 10))
        XCTAssertTrue(sheet?.message.contains("Friday 26 March 2027") ?? false, sheet?.message ?? "")
    }

    func testTheTimeZoneIsReadOnEveryCall() {
        let home = NSTimeZone.default
        defer { NSTimeZone.default = home }
        AgendaChanges.device = { .current }
        for zone in ["Europe/London", "America/New_York"] {
            NSTimeZone.default = TimeZone(identifier: zone)!
            XCTAssertEqual(AgendaChanges.calendar.timeZone.identifier, zone)
        }
    }

    func testALongerEventKeepsItsLastDayAndEndTime() {
        // The clocks go forward between the two weekends.
        let trip = event("1", "Trip", at(3, 26, 9), at(3, 29, 17))
        XCTAssertEqual(changed(trip, date: "2027-04-02")?.end, at(4, 5, 17))
        let conference = event("2", "Conference", at(5, 3, 9), at(5, 5, 17))
        XCTAssertEqual(changed(conference, end: "18:00")?.end, at(5, 5, 18))
    }

    func testAnAlertOnADateOnlyReminderRingsAtTheNewTime() {
        var old = reminder("r", "Tax", at(3, 24))
        old.allDay = true
        var new = old
        new.start = at(3, 24, 17)
        new.allDay = false
        XCTAssertEqual(AgendaRules.alarm(at(3, 24, 9), from: old, to: new), at(3, 24, 17))
        new.start = at(3, 25)
        new.allDay = true
        XCTAssertEqual(AgendaRules.alarm(at(3, 24, 9), from: old, to: new), at(3, 25, 9))
    }

    func testAChangeThatChangesNothingIsNotLoggedAsDone() async {
        store.list = [event("1", "Dentist", at(3, 24, 10), at(3, 24, 11))]
        let env = ToolEnv(userText: "Move it to 10.")
        let (said, sheet) = await run("change_event", ["find": "dentist", "start": "10:00"], env: env)
        XCTAssertNil(sheet)
        XCTAssertTrue(said.contains("already like that"), said)
        XCTAssertEqual(env.failureCode, "nothing_to_change")
        XCTAssertNotEqual(ActionLog.reason("nothing_to_change"), ActionLog.reason("unknown"))
    }

    func testARefusalThatWroteNothingLeavesTheOneActionFree() async {
        let old = event("1", "Dentist", at(3, 24, 10), at(3, 24, 11))
        let env = ToolEnv(userText: "Delete the dentist.")
        store.list = [old]
        _ = await run("delete_event", ["find": "dentist"], env: env, meanwhile: { self.store.list = [] })
        store.list = [old]
        let again = await run("delete_event", ["find": "dentist"], env: env)
        XCTAssertNotNil(again.sheet, again.said)
        XCTAssertEqual(store.applied.map { $0.id }, ["1"])
    }

    func testASeriesLeftAloneLeavesTheOneActionFree() async {
        var item = reminder("r", "Water plants", at(3, 24, 9))
        item.repeats = true
        store.list = [item]
        let env = ToolEnv(userText: "Delete the plants reminder.")
        _ = await run("delete_reminder", ["find": "plants"], env: env)
        _ = await run("delete_reminder", ["find": "plants"], all: true, env: env)
        XCTAssertEqual(store.applied.count, 1)
    }
}
