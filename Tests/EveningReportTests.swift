import XCTest
@testable import Jarvis

/// "Give me my evening report"
final class EveningReportTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_052_400)   // December 23, 2026, 19:00 UTC
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private func entry(_ tool: String, _ outcome: ActionOutcome = .done, hoursAgo: Double = 1) -> ActionLogEntry {
        ActionLogEntry(time: now.addingTimeInterval(-hoursAgo * 3600), tool: tool, outcome: outcome, code: "ok")
    }
    private func today(_ log: [ActionLogEntry]) -> String { EveningReport.today(log, now: now, calendar: calendar) }

    func testTheSentencesAndOnlyThose() {
        func read(_ s: String) -> OfflineIntent { OfflineParser.parse(s, now: now, calendar: calendar, names: ["alfred"]) }
        for s in ["Evening report", "Alfred, give me my evening report please", "read me the evening report", "sum up my day", "What did you do today?", "what have you done for me today"] {
            XCTAssertEqual(read(s), .evening, s)
        }
        for s in ["write an evening report for my boss", "what did you do", "what did Napoleon do today", "sum up my day at school in French"] {
            XCTAssertNotEqual(read(s), .evening, s)
        }
    }

    func testItCountsWhatWasDone() {
        XCTAssertEqual(today([entry("set_timer"), entry("set_timer"), entry("create_reminder"), entry("save_note")]),
                       "Today I saw to a new reminder, 2 timers and a note, master.")
        XCTAssertEqual(today([entry("set_alarm")]), "Today I saw to an alarm, master.")
    }

    func testWhatHeOnlyOpenedIsNotCalledDone() {
        XCTAssertEqual(today([entry("send_message", .opened)]), "I opened a text message for you to finish, master.")
        XCTAssertEqual(today([entry("set_timer"), entry("send_message", .opened)]), "Today I saw to a timer, master. I also opened a text message for you to finish.")
    }

    func testRefusalsReadingAndOtherDaysDoNotCount() {
        let quiet = "A quiet day, master. My log shows nothing done for you today."
        XCTAssertEqual(today([]), quiet)
        XCTAssertEqual(today([entry("call", .declined), entry("call", .failed), entry("create_event", .waited), entry("send_email", .blockedByUltron)]), quiet)
        XCTAssertEqual(today([entry("list_events"), entry("model_call"), entry("get_weather")]), quiet)
        XCTAssertEqual(today([entry("set_timer", hoursAgo: 20), entry("set_timer", hoursAgo: -1)]), quiet)
    }

    func testEveryDeedIsANameTheLogKnows() {
        for tool in ActionLog.toolNames.keys {
            let line = today([entry(tool)])
            XCTAssertTrue(line.hasPrefix("Today I saw to ") || line.hasPrefix("A quiet day"), tool)
        }
        XCTAssertEqual(ActionLog.toolNames.keys.filter { today([entry($0)]).hasPrefix("Today") }.count, 16)
    }
}
