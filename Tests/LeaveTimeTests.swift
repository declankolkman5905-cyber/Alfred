import XCTest
@testable import Jarvis

/// "When do I have to leave?"
final class LeaveTimeTests: XCTestCase {
    private typealias Visit = LeaveTime.Visit
    private let now = Date(timeIntervalSince1970: 1_798_000_040)   // 20 s past a full minute
    private func visit(_ title: String, _ minutes: Double, _ place: String = "Elm Street 4\nSpringfield") -> Visit {
        Visit(title: title, start: now.addingTimeInterval(minutes * 60 - 20), place: place)
    }
    private func plan(_ visits: [Visit], about: String? = nil, way: LeaveTime.Way = .car, _ travel: LeaveTime.Travel) async -> LeaveTime.Answer {
        await LeaveTime.plan(visits, about: about, way: way, now: now) { _, _ in travel }
    }

    func testTheSentencesAndOnlyThose() {
        func read(_ s: String) -> OfflineIntent { OfflineParser.parse(s, names: ["alfred"]) }
        for s in ["When do I have to leave?", "Alfred, when should I leave", "what time do I need to set off", "when must I head out"] {
            XCTAssertEqual(read(s), .leave(for: nil, by: .car, remind: false), s)
        }
        XCTAssertEqual(read("when do I have to leave for my dentist appointment"), .leave(for: "dentist appointment", by: .car, remind: false))
        XCTAssertEqual(read("when should I leave for the dentist on foot"), .leave(for: "dentist", by: .foot, remind: false))
        XCTAssertEqual(read("when should I leave by train"), .leave(for: nil, by: .transit, remind: false))
        for s in ["remind me when I have to leave", "tell me when it's time to leave", "let me know when I should set off"] {
            XCTAssertEqual(read(s), .leave(for: nil, by: .car, remind: true), s)
        }
        // Another day, or another question: not his to answer here.
        for s in ["when do I have to leave for tomorrow", "when does the train leave", "when did she leave", "when should I leave my husband", "when should I leave the EU"] {
            if case .leave = read(s) { XCTFail(s) }
        }
    }

    func testTheTimeToLeaveHasTenMinutesToSpare() async {
        let a = await plan([visit("Dentist", 60)], .seconds(25 * 60))
        XCTAssertEqual(a.leaveAt, visit("", 25).start)
        XCTAssertTrue(a.say.hasPrefix("Leave by \(LeaveTime.clock(visit("", 25).start)), master. Dentist begins at"), a.say)
        XCTAssertTrue(a.say.contains("about 25 minutes by car to Elm Street 4."), a.say)
        // Part of a minute counts against him, never for him.
        let b = await plan([visit("Dentist", 60)], .seconds(25 * 60 + 1))
        XCTAssertEqual(b.leaveAt, visit("", 24).start)
    }

    func testTooLateIsSaidAndNoAlertIsLeftOver() async {
        let hurry = await plan([visit("Dentist", 30)], .seconds(25 * 60))
        XCTAssertTrue(hurry.say.hasPrefix("Leave now, master."), hurry.say)
        XCTAssertNil(hurry.leaveAt)
        let late = await plan([visit("Dentist", 30)], .seconds(31 * 60))
        XCTAssertTrue(late.say.hasPrefix("You will be late"), late.say)
        XCTAssertNil(late.leaveAt)
    }

    func testWithoutATravelTimeHeInventsNone() async {
        for t in [LeaveTime.Travel.nowhere, .noLocation, .noAnswer, .seconds(7 * 3600)] {
            let a = await plan([visit("Dentist", 600)], t)
            XCTAssertNil(a.leaveAt, "\(t)")
            XCTAssertFalse(a.say.contains("Leave by"), a.say)
            XCTAssertTrue(a.say.contains("Dentist begins at"), a.say)
        }
    }

    func testTheNextOneWithAPlaceCountsOrTheOneNamed() {
        let all = [visit("Dinner with Ann", 300, "Rosa's"), visit("Stand-up", 20, "https://zoom.us/j/1"), visit("Dentist", 90), visit("Gone", -5)]
        XCTAssertEqual(LeaveTime.pick(all, about: nil, now: now)?.title, "Dentist")
        XCTAssertEqual(LeaveTime.pick(all, about: "dinner", now: now)?.title, "Dinner with Ann")
        XCTAssertEqual(LeaveTime.pick(all, about: "dentist appointment", now: now)?.title, "Dentist")
        XCTAssertNil(LeaveTime.pick(all, about: "concert", now: now))
        for s in ["", "  ", "Microsoft Teams Meeting", "Google Meet", "Online", "Phone call"] { XCTAssertFalse(LeaveTime.isPlace(s), s) }
        for s in ["Elm Street 4", "Callaghan's Pub", "Room 12, City Hospital"] { XCTAssertTrue(LeaveTime.isPlace(s), s) }
    }

    @MainActor func testAPlaceThatIsNotInTheCalendarGoesOnToTheAI() {
        XCTAssertTrue(OfflineBrain.leavesToAI("airport", []))
        XCTAssertFalse(OfflineBrain.leavesToAI("dentist", [visit("Dentist", 90)], now: now))
        XCTAssertFalse(OfflineBrain.leavesToAI(nil, []), "he says that he sees no appointment")
    }

    func testLengthsAndTheAlarmsTime() {
        XCTAssertEqual([30, 60, 61, 3600, 3660, 7500].map { LeaveTime.length($0) },
                       ["1 minute", "1 minute", "2 minutes", "1 hour", "1 hour and 1 minute", "2 hours and 5 minutes"])
        let at = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60 + 7200)
        XCTAssertEqual(Tools.parseWhen(LeaveTime.stamp(at), future: true)?.0, at)
    }

    @MainActor func testOnALockedIPhoneNothingFromTheCalendarIsSaid() async {
        let out = await DeviceLock.$assumed.withValue(true) { await OfflineBrain.shared.handle("when do I have to leave", problem: nil) }
        XCTAssertEqual(out.text, DeviceLock.line)
        XCTAssertTrue(out.actions.isEmpty)
    }
}
