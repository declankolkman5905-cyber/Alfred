import XCTest
@testable import Jarvis

/// When a shortcut that is not a listed helper may be offered.
final class ShortcutGateTests: XCTestCase {
    private func ran(_ name: String, _ words: String) -> Bool { ActionGate.askedToRun(name, in: words) }

    func testTheOwnerNamesItAndAsksForIt() {
        for verb in ["run", "start", "launch", "use", "execute", "trigger", "open"] {
            XCTAssertTrue(ran("Movie Night", "\(verb) movie night"), verb)
        }
        XCTAssertTrue(ran("movie night", "Could you RUN my Movie Night shortcut, please?"))
        XCTAssertTrue(ran("Lights (low)", "run Lights (low)."))
    }

    func testTheNameAloneIsNotARequest() {
        XCTAssertFalse(ran("Movie Night", "What did we watch on movie night?"))
        XCTAssertFalse(ran("Movie Night", "open the calendar"))
    }

    func testOnlyWholeWordsCount() {
        XCTAssertFalse(ran("art", "start the car"))
        XCTAssertFalse(ran("Movie Night", "run movie nightly"))
        XCTAssertFalse(ran("Movie Night", "the runway lights for movie night"))
        XCTAssertFalse(ran("M.vie", "run movie"))
    }

    func testARefusalIsNotARequest() {
        for words in ["don't run movie night", "Don’t start movie night", "do not open movie night",
                      "never launch movie night", "no need to trigger movie night", "please don't ever use movie night"] {
            XCTAssertFalse(ran("Movie Night", words), words)
        }
    }

    func testVeryShortNamesStayRefused() {
        XCTAssertFalse(ran("", "run it"))
        XCTAssertFalse(ran("tv", "run tv"))
    }
}

/// What the directions sheet says, and which device values are accepted.
final class ToolArgumentTests: XCTestCase {
    func testDirectionsSheetShowsTheModeMapsOpens() {
        for (code, mode) in [("w", "Walking"), ("r", "Transit"), ("d", "Driving"), ("bike", "Driving")] {
            let action = PendingAction(url: URL(string: "https://maps.apple.com/?daddr=Baker%20Street&dirflg=\(code)")!, label: "Maps opens")
            XCTAssertTrue(action.approvalMessage.contains("Destination: Baker Street\nTravel mode: \(mode)"), code)
        }
    }

    private func json(_ text: String) -> Any? {
        (try? JSONSerialization.jsonObject(with: Data("{\"v\":\(text)}".utf8)) as? [String: Any])?["v"]
    }

    func testSwitchValuesModelsSend() {
        for v in ["true", "1", "\"on\"", "\"True\"", "\"1\""] { XCTAssertEqual(ActionGate.switchState(json(v)), true, v) }
        for v in ["false", "0", "\"off\"", "\"FALSE\"", "\"0\""] { XCTAssertEqual(ActionGate.switchState(json(v)), false, v) }
        for v in ["null", "2", "\"\"", "\"maybe\"", "[true]"] { XCTAssertNil(ActionGate.switchState(json(v)), v) }
        XCTAssertNil(ActionGate.switchState(nil))
    }

    func testBrightnessValuesModelsSend() {
        for (v, level) in [("0", 0), ("1", 1), ("0.4", 0.4), ("\"0.4\"", 0.4), ("60", 0.6), ("\"60\"", 0.6), ("\"60%\"", 0.6), ("100", 1)] {
            XCTAssertEqual(ActionGate.brightness(json(v)), level, v)
        }
        for v in ["null", "true", "false", "-0.1", "101", "\"\"", "\"bright\"", "\"nan\"", "\"inf\""] { XCTAssertNil(ActionGate.brightness(json(v)), v) }
        XCTAssertNil(ActionGate.brightness(nil))
    }
}
