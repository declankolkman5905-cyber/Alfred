import XCTest
@testable import Jarvis

final class ActionConsentTests: XCTestCase {
    func testFindCheckmateRequiresScreenApproval() async {
        let result = await ChessFlow.find(moves: 5, authorize: { false })
        XCTAssertNil(result)
        XCTAssertFalse(FindCheckmateIntent.openAppWhenRun)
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

    func testTwoToolEnvsOnOneSessionShareItsState() {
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
}

/// The real gate on the shared Assistant, in the hosted app. The links use a scheme nothing opens.
@MainActor
final class ConsentGateTests: XCTestCase {
    private let a = Assistant.shared

    override func setUp() async throws {
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "the gate only asks while the app is on screen")
        await reset()
    }

    override func tearDown() async throws {
        await reset()
    }

    private func reset() async {
        a.pilotOpen = false
        a.cancelCurrent()
        // Let a cancelled action's task finish before the next test counts prompts.
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    private func until(_ condition: () -> Bool) async {
        var tries = 0
        while !condition() && tries < 200 {
            tries += 1
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func ask() async -> (Task<Bool, Never>, UUID?) {
        let task = Task { await a.requestConsent(title: "Test?", message: "Test") }
        await until { a.consentPrompt != nil }
        return (task, a.consentPrompt?.id)
    }

    private func action(preapproved: Bool) -> PendingAction {
        var action = PendingAction(url: URL(string: "alfred-test-nothing://x")!, label: "the test link opens")
        action.origin = .ownerOnly
        action.preapproved = preapproved
        return action
    }

    func testApproveAndDenyAnswerTheRequest() async {
        for answer in [true, false] {
            let (task, id) = await ask()
            a.resolveConsent(answer, requestID: id)
            let result = await task.value
            XCTAssertEqual(result, answer)
            XCTAssertNil(a.consentPrompt)
        }
    }

    func testCancellingTheTaskFailsClosed() async {
        let (task, _) = await ask()
        task.cancel()
        let result = await task.value
        XCTAssertFalse(result)
        XCTAssertNil(a.consentPrompt)
    }

    func testSecondRequestIsRefusedAndAStaleIDIsIgnored() async {
        let (task, id) = await ask()
        let second = await a.requestConsent(title: "Second?", message: "Second")
        XCTAssertFalse(second)
        a.resolveConsent(true, requestID: UUID())
        XCTAssertEqual(a.consentPrompt?.id, id)
        a.resolveConsent(false, requestID: id)
        let result = await task.value
        XCTAssertFalse(result)
    }

    func testOnlyAPreapprovedActionOpensWithoutASheet() async {
        a.perform(action(preapproved: true))
        await until { a.phase != .preparing }
        XCTAssertNil(a.consentPrompt)
        XCTAssertNil(a.pendingAction)
        XCTAssertTrue(a.phase == .listening || a.phase == .sleeping, "a failed open must still stand down")

        a.perform(action(preapproved: false))
        await until { a.consentPrompt != nil }
        XCTAssertNotNil(a.consentPrompt)
    }

    func testAnActionWaitsForThePilotSheetInsteadOfBeingRefused() async {
        a.pilotOpen = true
        a.perform(action(preapproved: false))
        XCTAssertNotNil(a.pendingAction)
        XCTAssertNil(a.consentPrompt)
        a.pilotOpen = false
        a.runWaiting()
        await until { a.consentPrompt != nil }
        XCTAssertNotNil(a.consentPrompt)
        XCTAssertNil(a.pendingAction)
    }

    func testGoingToTheBackgroundKeepsTheActionAndAsksAgain() async {
        a.perform(action(preapproved: false))
        await until { a.consentPrompt != nil }
        let first = a.consentPrompt?.id
        a.appEnteredBackground()   // the app is in fact still active, so it is asked again at once
        await until { a.consentPrompt != nil && a.consentPrompt?.id != first }
        XCTAssertNotNil(a.consentPrompt)
        XCTAssertNotEqual(a.consentPrompt?.id, first)
    }

    func testADraftDoesNotDisturbAnOpenSheetAndFaceTapDoesNotRefuseIt() async {
        let (task, id) = await ask()
        XCTAssertTrue(a.keepDraft(action(preapproved: false)))
        XCTAssertFalse(a.keepDraft(action(preapproved: false)), "the one slot is taken")
        a.faceTap()
        XCTAssertEqual(a.consentPrompt?.id, id)
        XCTAssertNotNil(a.pendingAction)
        a.resolveConsent(false, requestID: id)
        _ = await task.value
    }

    func testACancelWithTheNameDropsTheWaitingAction() async {
        for words in ["Cancel, Alfred", "Stop, Alfred", "Alfred, never mind", "Don\u{2019}t", "No thanks", "Stop that", "Cancel it"] {
            a.pilotOpen = true
            a.perform(action(preapproved: false))
            XCTAssertNotNil(a.pendingAction)
            a.ask(words)
            await until { a.pendingAction == nil }
            XCTAssertNil(a.pendingAction, words)
        }
    }

    func testAReplyCutOffLeavesItsActionWaiting() async {
        let cuts: [(String, () -> Void)] = [("a call", { self.a.voiceInterrupted() }), ("microphone off", { self.a.voice.stop() }),
                                            ("other speech", { self.a.previewVoice() })]
        for (what, cut) in cuts {
            await reset()
            a.pilotOpen = true   // holds the action back so it can be seen
            a.speakingAction = action(preapproved: false)
            cut()
            XCTAssertNil(a.speakingAction, what)
            XCTAssertNotNil(a.pendingAction, what)
        }
    }

    func testACallDuringListeningLetsTheWaitingActionBeOffered() async throws {
        a.pilotOpen = true
        a.perform(action(preapproved: false))
        a.pilotOpen = false
        a.voice.listenForCommand(timeout: 60)
        try XCTSkipUnless(a.voice.mode == .command, "needs a microphone")
        XCTAssertFalse(a.runWaiting(), "the owner is talking")
        a.voiceInterrupted()
        a.voiceSettled()
        await until { a.consentPrompt != nil }
        XCTAssertNotNil(a.consentPrompt)
    }

    func testOnlyTheNameIsNotACommand() {
        for name in ["Hey Alfred", "Alfred", "hey, Jarvis!"] { XCTAssertTrue(Assistant.isOnlyName(name), name) }
        for command in ["", "Hey", "Please", "OK, Alfred", "Cancel, Alfred"] { XCTAssertFalse(Assistant.isOnlyName(command), command) }
    }

    func testOnlyAWholeClearUtteranceAnswersTheSheet() {
        for yes in ["Yes.", "Approve", "Go ahead, please", "yes, Alfred"] {
            XCTAssertEqual(Assistant.spokenAnswer(yes), true, yes)
        }
        for no in ["No.", "Stop", "cancel", "Don\u{2019}t"] {
            XCTAssertEqual(Assistant.spokenAnswer(no), false, no)
        }
        for unclear in ["", "yes or no", "what is it", "I did not say yes", "no, go ahead"] {
            XCTAssertNil(Assistant.spokenAnswer(unclear), unclear)
        }
    }
}
