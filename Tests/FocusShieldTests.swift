import XCTest
@testable import Jarvis

final class FocusShieldTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testCommandsSupportWakeWordsDefaultTimedStatusAndStandDown() {
        XCTAssertEqual(FocusShieldCommand.parse("lock down the lab"), .engage(minutes: nil))
        XCTAssertEqual(FocusShieldCommand.parse("Alfred, lock down the lab"), .engage(minutes: nil))
        XCTAssertEqual(FocusShieldCommand.parse("Hey Jarvis, focus shield for 45 minutes"), .engage(minutes: 45))
        XCTAssertEqual(FocusShieldCommand.parse("protocol zero for 2 hours"), .engage(minutes: 120))
        XCTAssertEqual(FocusShieldCommand.parse("do not disturb me for 30 minutes"), .engage(minutes: 30))
        XCTAssertEqual(FocusShieldCommand.parse("shield status"), .status)
        XCTAssertEqual(FocusShieldCommand.parse("how long left"), .status)
        XCTAssertEqual(FocusShieldCommand.parse("stand down"), .standDown)
        XCTAssertEqual(FocusShieldCommand.parse("drop the shield"), .standDown)
    }

    func testCommandsRejectBadDurationsAndUnrelatedPhrases() {
        for phrase in [
            "lock down the lab for 0 minutes",
            "lock down the lab for 241 minutes",
            "focus shield for 5 hours",
            "protocol zero for forever"
        ] {
            XCTAssertEqual(FocusShieldCommand.parse(phrase), .badDuration, phrase)
        }
        XCTAssertNil(FocusShieldCommand.parse("lock down the kitchen"))
        XCTAssertNil(FocusShieldCommand.parse("how is the weather"))
        XCTAssertNil(FocusShieldCommand.parse("please stand down"))
    }

    func testNotePayloadKeepsPunctuationAndCase() {
        XCTAssertEqual(
            FocusShieldCommand.parse("Alfred, note this for later: Call Dr. Smith at 7:30!"),
            .note("Call Dr. Smith at 7:30!")
        )
    }

    func testDefaultDurationAndActiveRestartPreserveDeadlineAndQueue() {
        var state = FocusShieldState()
        XCTAssertEqual(state.activate(now: start), .started)
        XCTAssertEqual(state.deadline, start.addingTimeInterval(25 * 60))
        XCTAssertEqual(state.remainingMinutes(now: start), 25)

        XCTAssertEqual(state.enqueueNote("Take the charger.", now: start), .queued)
        let deadline = state.deadline
        XCTAssertEqual(
            state.activate(now: start.addingTimeInterval(60), durationMinutes: 45),
            .alreadyActive(remainingMinutes: 24)
        )
        XCTAssertEqual(state.deadline, deadline)
        XCTAssertEqual(state.queuedItems.map(\.text), ["Take the charger."])
    }

    func testChatterAndNotesAreQueuedSeparately() {
        var state = FocusShieldState()
        XCTAssertEqual(state.enqueueNote("Private errand.", now: start), .inactive)

        _ = state.activate(now: start)
        XCTAssertEqual(state.enqueueChatter("The kettle is ready.", now: start), .queued)
        XCTAssertEqual(state.enqueueNote("Call the dentist at 9.", now: start), .queued)
        XCTAssertEqual(state.queuedItems.map(\.kind), [.chatter, .note])
        XCTAssertEqual(state.queuedItems.map(\.text), ["The kettle is ready.", "Call the dentist at 9."])
    }

    func testManualStandDownReturnsDigestOnceAndClearsQueue() {
        var state = FocusShieldState()
        _ = state.activate(now: start)
        _ = state.enqueueNote("Call the dentist.", now: start)
        _ = state.enqueueChatter("The timer has finished.", now: start)

        let digest = state.standDown(now: start.addingTimeInterval(10), isLocked: false)
        XCTAssertEqual(
            digest,
            "Shield down, master. While you were away: 1 note and 1 update. Note: Call the dentist; Update: The timer has finished."
        )
        XCTAssertTrue(state.queuedItems.isEmpty)
        XCTAssertNil(state.standDown(now: start, isLocked: false))
    }

    func testLockedStandDownRedactsAndKeepsDigestUntilUnlock() {
        var state = FocusShieldState()
        _ = state.activate(now: start)
        _ = state.enqueueNote("Passport is in the blue drawer.", now: start)
        _ = state.enqueueChatter("The washing is finished.", now: start)

        let redacted = state.standDown(now: start, isLocked: true)
        XCTAssertEqual(redacted, "Shield down, master. 2 private items held. Unlock and I shall read them.")
        XCTAssertTrue(state.pendingUnlockDigest)
        XCTAssertFalse(redacted?.contains("blue drawer") ?? true)

        XCTAssertNil(state.releasePendingDigest(isLocked: true))
        let full = state.releasePendingDigest(isLocked: false)
        XCTAssertEqual(
            full,
            "Shield down, master. While you were away: 1 note and 1 update. Note: Passport is in the blue drawer; Update: The washing is finished."
        )
        XCTAssertTrue(state.queuedItems.isEmpty)
        XCTAssertFalse(state.pendingUnlockDigest)
    }

    func testTimedShieldExpiresAtDeadlineAndOnlyOnce() {
        var state = FocusShieldState()
        _ = state.activate(now: start, durationMinutes: 2)
        _ = state.enqueueChatter("A routine update.", now: start)

        XCTAssertTrue(state.isActive(now: start.addingTimeInterval(119)))
        XCTAssertNil(state.expire(now: start.addingTimeInterval(119), isLocked: false))
        XCTAssertEqual(
            state.expire(now: start.addingTimeInterval(120), isLocked: false),
            "Shield down, master. While you were away: 1 update. Update: A routine update."
        )
        XCTAssertFalse(state.isActive(now: start.addingTimeInterval(121)))
        XCTAssertNil(state.expire(now: start.addingTimeInterval(180), isLocked: false))
    }

    func testQueueCapDropsOldestChatterBeforeNotes() {
        var state = FocusShieldState()
        _ = state.activate(now: start)
        for index in 0..<49 {
            XCTAssertEqual(state.enqueueNote("Note \\(index)", now: start), .queued)
        }
        XCTAssertEqual(state.enqueueChatter("Old chatter", now: start), .queued)
        XCTAssertEqual(state.queuedItems.count, 50)

        XCTAssertEqual(state.enqueueNote("Final note", now: start), .queued)
        XCTAssertEqual(state.queuedItems.count, 50)
        XCTAssertEqual(state.droppedChatter, 1)
        XCTAssertFalse(state.queuedItems.contains { $0.text == "Old chatter" })
        XCTAssertTrue(state.queuedItems.contains { $0.text == "Note 0" })
        XCTAssertEqual(state.enqueueNote("One note too many", now: start), .full)
    }

    func testFullChatterQueueDropsOldestAndKeepsNewestUpdate() {
        var state = FocusShieldState()
        _ = state.activate(now: start)
        for index in 0..<FocusShieldState.maximumQueuedItems {
            XCTAssertEqual(state.enqueueChatter("Update \(index)", now: start), .queued)
        }
        XCTAssertEqual(state.enqueueChatter("Newest update.", now: start), .queued)
        XCTAssertEqual(state.queuedItems.count, 50)
        XCTAssertEqual(state.droppedChatter, 1)
        XCTAssertFalse(state.queuedItems.contains { $0.text == "Update 0" })
        XCTAssertTrue(state.queuedItems.contains { $0.text == "Newest update." })
    }

    @MainActor
    func testOnlyProactiveNormalPrioritySpeechIsHeld() {
        let controller = FocusShieldController()
        _ = controller.activate(minutes: 25, now: start)
        XCTAssertTrue(controller.hold("Proactive update.", priority: .normal, now: start))
        XCTAssertFalse(controller.hold("Urgent alarm.", priority: .urgent, now: start))
        XCTAssertFalse(controller.hold("Reply to the owner.", priority: .interactive, now: start))
        XCTAssertEqual(controller.state.queuedItems.map(\.text), ["Proactive update."])
    }

    func testDigestReportsDroppedChatterWithoutExposingIt() {
        var state = FocusShieldState()
        _ = state.activate(now: start)
        for index in 0..<50 { _ = state.enqueueChatter("Update \\(index)", now: start) }
        _ = state.enqueueChatter("Not retained.", now: start)

        let digest = state.standDown(now: start, isLocked: false) ?? ""
        XCTAssertTrue(digest.contains("1 older updates dropped to protect your notes"))
        XCTAssertFalse(digest.contains("Not retained"))
    }
}
