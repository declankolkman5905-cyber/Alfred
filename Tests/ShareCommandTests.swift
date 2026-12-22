import XCTest
@testable import Jarvis

@MainActor final class ShareCommandTests: XCTestCase {
    func testAskingToShareOpensTheSheetOnce() {
        let before = Assistant.shared.sharingSheet
        Assistant.shared.shareScreen()
        XCTAssertEqual(Assistant.shared.sharingSheet, before + 1)
        Assistant.shared.stopSharing()
        XCTAssertEqual(Assistant.shared.sharingSheet, before + 1)
    }

    func testOnlyChessAndHomeworkGoalsAddRulesToThePilotPrompt() {
        XCTAssertTrue(PilotController.hint(for: "Help me with this Chess game").contains("one move at a time"))
        XCTAssertTrue(PilotController.hint(for: "my maths homework").contains("Homework:"))
        for goal in ["Turn on Dark Mode", "open my exercise app", "aftermath of the storm", ""] {
            XCTAssertEqual(PilotController.hint(for: goal), "", goal)
        }
        XCTAssertTrue(PilotController.prompt(goal: "Turn on Dark Mode", history: []).hasPrefix("Goal: Turn on Dark Mode\nEarlier steps (JSON):"))
    }

    func testWaitingForTheShareEndsWithStop() {
        let pilot = PilotController()
        pilot.startWhenShared(goal: "  ")
        XCTAssertFalse(pilot.waiting)
        pilot.startWhenShared(goal: "chess")
        XCTAssertTrue(pilot.waiting)
        pilot.stop()
        XCTAssertFalse(pilot.waiting)
        XCTAssertFalse(pilot.running)
    }

    func testStopSharingAlsoEndsAWaitingPilot() {
        let pilot = PilotController()
        pilot.startWhenShared(goal: "chess")
        XCTAssertTrue(Assistant.shared.pilot === pilot)
        Assistant.shared.stopSharing()
        XCTAssertFalse(pilot.waiting)
    }

    func testThePilotIsToldTheOwnerMayStillBeOnTheWay() {
        XCTAssertTrue(PilotController.prompt(goal: "chess", history: []).contains("still on the way"))
    }

    func testAnAgentCannotOpenTheSharingSheet() {
        for tool in ["share_screen", "stop_sharing", "start_pilot"] {
            XCTAssertEqual(ConsentPolicy.decide(tool, OriginFacts(agent: true, sharingOff: true), mode: "smart"), .askWithOwnerCheck, tool)
        }
    }
}
