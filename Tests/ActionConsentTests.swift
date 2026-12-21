import XCTest
@testable import Jarvis

final class ActionConsentTests: XCTestCase {
    func testFindCheckmateRequiresScreenApproval() async {
        let result = await ChessFlow.find(moves: 5, authorize: { false })
        XCTAssertNil(result)
        XCTAssertTrue(FindCheckmateIntent.openAppWhenRun)
    }

    func testReadConsentScopesDoNotCrossPeopleOrPurposes() {
        XCTAssertNotEqual(ReadConsentScope.weatherLocation, ReadConsentScope.conversationLocation)
        XCTAssertNotEqual(ReadConsentScope.contact("Alice"), ReadConsentScope.contact("Bob"))
        XCTAssertEqual(ReadConsentScope.contact(" Alice "), ReadConsentScope.contact("alice"))
        XCTAssertNotEqual(ReadConsentScope.agent("Researcher"), ReadConsentScope.agent("Planner"))
        XCTAssertNotEqual(ReadConsentScope.calendar(days: 1), ReadConsentScope.calendar(days: 14))
        XCTAssertNotEqual(ReadConsentScope.reminders(all: false), ReadConsentScope.reminders(all: true))
    }

    func testOwnerOnlyActionSkipsOnlyTheAdditionalDeviceAuthentication() {
        XCTAssertFalse(ActionGate.needsOwner(.ownerOnly))
    }

    func testOutsideContentRequiresDeviceOwnerAuthentication() {
        XCTAssertTrue(ActionGate.needsOwner(.outsideContent))
    }

    func testMissingOriginRequiresDeviceOwnerAuthenticationAfterRestart() {
        XCTAssertTrue(ActionGate.needsOwner(nil))
    }

    func testImageInputCountsAsOutsideContent() {
        XCTAssertEqual(
            ActionGate.origin(sawOutsideContent: false, sawImage: true),
            .outsideContent
        )
    }

    func testNativeActionApprovalPreviewDoesNotPretendToSendMessage() {
        let action = PendingAction(
            url: URL(string: "sms:+15551234567&body=Meet%20at%20six")!,
            label: "Messages opens with the text ready; the user taps Send",
            preview: "To: +15551234567\nMessage:\nMeet at six"
        )

        XCTAssertTrue(action.approvalMessage.contains("To: +15551234567"))
        XCTAssertTrue(action.approvalMessage.contains("Meet at six"))
        XCTAssertTrue(action.approvalMessage.contains("Nothing has been sent or run yet"))
        XCTAssertTrue(action.approvalMessage.contains("you must still press Send"))
    }

    func testRestoredSMSActionRebuildsMessagePreview() {
        // After a notification resume/restart the in-memory preview may be gone.
        let action = PendingAction(
            url: URL(string: "sms:+15551234567&body=Please%20call%20me")!,
            label: "Messages opens with the text ready; the user taps Send"
        )

        XCTAssertTrue(action.approvalMessage.contains("To: +15551234567"))
        XCTAssertTrue(action.approvalMessage.contains("Please call me"))
    }

    func testRestoredEmailActionRebuildsSubjectAndBodyPreview() {
        let action = PendingAction(
            url: URL(string: "mailto:hello@example.com?subject=Meeting&body=Please%20confirm")!,
            label: "Mail opens with the email ready; the user taps Send"
        )

        XCTAssertTrue(action.approvalMessage.contains("hello@example.com"))
        XCTAssertTrue(action.approvalMessage.contains("Meeting"))
        XCTAssertTrue(action.approvalMessage.contains("Please confirm"))
    }

    func testOpenedActionOutcomeDoesNotClaimMessageWasSent() {
        XCTAssertEqual(ActionOutcome.opened.rawValue, "Opened for your review")
        XCTAssertEqual(ActionLog.reason("opened_for_review"), "The destination opened; any final step remains for you.")
    }

    func testNestedAgentsShareConsentScopesAndActionBudget() {
        let session = ToolSession()
        let parent = ToolEnv(userText: "Plan my day.", session: session)
        let child = ToolEnv(userText: "Check my calendar.", session: session)

        parent.deniedReads.insert("calendar")
        parent.grantedReads.insert("contacts")
        parent.screenAccessDenied = true
        parent.sideEffectCount = 1
        child.sawUntrustedToolOutput = true

        XCTAssertTrue(child.deniedReads.contains("calendar"))
        XCTAssertTrue(child.grantedReads.contains("contacts"))
        XCTAssertTrue(child.screenAccessDenied)
        XCTAssertEqual(child.sideEffectCount, 1)
        XCTAssertTrue(parent.sawUntrustedToolOutput)
    }

    func testOnlyOnePhoneActionCanBePreparedPerTurn() {
        let env = ToolEnv(userText: "Open the calendar link.")
        let first = Tools.queue(env, "https://example.com/first", "Open the first link")
        let second = Tools.queue(env, "https://example.com/second", "Open the second link")

        XCTAssertTrue(first.contains("Prepared, not executed"))
        XCTAssertTrue(second.contains("only one action"))
        XCTAssertEqual(env.actions.count, 1)
        XCTAssertEqual(env.sideEffectCount, 1)
    }

    func testOwnerConfirmationReasonNamesTheActionAndIsBounded() {
        let reason = ActionGate.reason(
            assistant: "Alfred",
            label: "open a very long destination \(String(repeating: "x", count: 180))"
        )

        XCTAssertTrue(reason.hasPrefix("Alfred used saved or external context. Confirm:"))
        XCTAssertLessThanOrEqual(reason.count, 180)
    }

    func testContactActionsNeedAnAffirmativeCurrentRequest() {
        XCTAssertTrue(ToolAuthorization.contactActionAllowed("Please text Alex that I am running late."))
        XCTAssertTrue(ToolAuthorization.contactActionAllowed("Email Morgan the document."))
        XCTAssertFalse(ToolAuthorization.contactActionAllowed("What did Alex say about texting me?"))
        XCTAssertFalse(ToolAuthorization.contactActionAllowed("Don't call Alex."))
        XCTAssertFalse(ToolAuthorization.contactActionAllowed("Thanks for the reminder about Alex."))
    }

    func testShortcutRequiresConfiguredNameAndExplicitRunVerb() {
        let configured = ["Focus Mode", "Evening Routine"]
        XCTAssertTrue(ToolAuthorization.shortcutActionAllowed(
            "Focus Mode", request: "Run Focus Mode.", configuredNames: configured
        ))
        XCTAssertFalse(ToolAuthorization.shortcutActionAllowed(
            "Focus Mode", request: "I have a Focus Mode shortcut.", configuredNames: configured
        ))
        XCTAssertFalse(ToolAuthorization.shortcutActionAllowed(
            "Focus Mode", request: "Do not run Focus Mode.", configuredNames: configured
        ))
        XCTAssertFalse(ToolAuthorization.shortcutActionAllowed(
            "Unknown", request: "Run Unknown.", configuredNames: configured
        ))
        XCTAssertFalse(ToolAuthorization.shortcutActionAllowed(
            "Focus Mode",
            request: "What is the best way to run a routine? I have a Focus Mode shortcut.",
            configuredNames: configured
        ))
        XCTAssertTrue(ToolAuthorization.shortcutActionAllowed(
            "Focus Mode", request: "I configured Focus Mode; please run it.", configuredNames: configured
        ))
    }

    func testClipboardReadRequiresAnExplicitCurrentRequest() {
        XCTAssertTrue(ToolAuthorization.clipboardReadAllowed("Read my clipboard."))
        XCTAssertTrue(ToolAuthorization.clipboardReadAllowed("Show me what is on the pasteboard."))
        XCTAssertFalse(ToolAuthorization.clipboardReadAllowed("What should I copy to my clipboard?"))
        XCTAssertFalse(ToolAuthorization.clipboardReadAllowed("Summarise this screenshot."))
    }

}
