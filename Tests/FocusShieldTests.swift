import XCTest
@testable import Jarvis

final class FocusShieldTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testCommandsSupportManualAndTimedShield() {
        XCTAssertEqual(FocusShieldCommand.parse("lock down the lab"), .engage(minutes: nil))
        XCTAssertEqual(FocusShieldCommand.parse("lock down lab for 25 minutes"), .engage(minutes: 25))
        XCTAssertEqual(FocusShieldCommand.parse("lock down the lab for 2 hours"), .engage(minutes: 120))
        XCTAssertEqual(FocusShieldCommand.parse("stand down"), .standDown)
        XCTAssertEqual(FocusShieldCommand.parse("stand down focus shield"), .standDown)
    }

    func testCommandsRejectOutOfRangeOrUnrelatedPhrases() {
        XCTAssertNil(FocusShieldCommand.parse("lock down the lab for 0 minutes"))
        XCTAssertNil(FocusShieldCommand.parse("lock down the lab for 5 hours"))
        XCTAssertNil(FocusShieldCommand.parse("lock down the kitchen"))
        XCTAssertNil(FocusShieldCommand.parse("please stand down"))
    }

    func testNormalLinesAreQueuedButUrgentLinesPassThrough() {
        var state = FocusShieldState()
        state.activate(now: start, durationMinutes: nil)

        XCTAssertTrue(state.enqueue("Your next appointment is in an hour.", priority: .normal, now: start))
        XCTAssertFalse(state.enqueue("Your meeting starts in five minutes.", priority: .urgent, now: start))
        XCTAssertFalse(state.enqueue("You asked me to read your calendar.", priority: .interactive, now: start))
        XCTAssertEqual(state.queuedLines, ["Your next appointment is in an hour."])
    }

    func testManualStandDownProducesDigestAndClearsState() {
        var state = FocusShieldState()
        state.activate(now: start, durationMinutes: nil)
        _ = state.enqueue("The laundry timer has finished.", priority: .normal, now: start)
        _ = state.enqueue("Your parcel was delivered.", priority: .normal, now: start)

        let digest = state.standDown(now: start.addingTimeInterval(30))
        XCTAssertEqual(
            digest,
            "Focus Shield is down, master. I held 2 non-urgent updates. 1: The laundry timer has finished; 2: Your parcel was delivered."
        )
        XCTAssertFalse(state.isActive(now: start.addingTimeInterval(31)))
        XCTAssertNil(state.standDown(now: start))
    }

    func testTimedShieldExpiresAtItsDeadline() {
        var state = FocusShieldState()
        state.activate(now: start, durationMinutes: 2)
        _ = state.enqueue("A routine update.", priority: .normal, now: start)

        XCTAssertTrue(state.isActive(now: start.addingTimeInterval(119)))
        XCTAssertEqual(
            state.expire(now: start.addingTimeInterval(120)),
            "Focus Shield is down, master. I held 1 non-urgent update. 1: A routine update."
        )
        XCTAssertFalse(state.isActive(now: start.addingTimeInterval(121)))
    }

    func testReactivatingShieldKeepsQueuedLinesAndReplacesDeadline() {
        var state = FocusShieldState()
        state.activate(now: start, durationMinutes: 2)
        _ = state.enqueue("Held line.", priority: .normal, now: start)
        state.activate(now: start.addingTimeInterval(30), durationMinutes: 5)

        XCTAssertEqual(state.queuedLines, ["Held line."])
        XCTAssertEqual(state.deadline, start.addingTimeInterval(330))
    }

    func testQueueIsBoundedAndDigestReportsOmittedLines() {
        var state = FocusShieldState()
        state.activate(now: start, durationMinutes: nil)
        for index in 0..<FocusShieldState.maximumQueuedLines + 2 {
            XCTAssertTrue(state.enqueue("Update \(index)", priority: .normal, now: start))
        }

        let digest = state.standDown(now: start) ?? ""
        XCTAssertTrue(digest.contains("26 non-urgent updates"))
        XCTAssertTrue(digest.contains("23 more, master."))
        XCTAssertFalse(digest.contains("Update 0"))
    }

    @MainActor
    func testControllerCallsBackWhenDeadlineHasPassedOnForegroundReturn() {
        let controller = FocusShieldController()
        var received: String?
        controller.onAutomaticStandDown = { received = $0 }
        controller.activate(minutes: 1, now: start)
        _ = controller.hold("A held item.", now: start)

        controller.appBecameActive(now: start.addingTimeInterval(60))

        XCTAssertEqual(received, "Focus Shield is down, master. I held 1 non-urgent update. 1: A held item.")
        XCTAssertFalse(controller.isActive)
    }
}
