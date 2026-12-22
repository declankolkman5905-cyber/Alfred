import AppIntents

// MARK: - "Find Checkmate" for Siri, Shortcuts and the Action button

/// Answers without opening Alfred, so the game stays on screen. With "Only when it matters" the owner asking is
/// enough; with "Every time" he must be asked in Alfred first, so Siri only says where to ask.
struct FindCheckmateIntent: AppIntent {
    static var title: LocalizedStringResource = "Find Checkmate"
    static var description = IntentDescription("Reads the chess board on your screen and looks for a forced mate.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Moves", default: 5, inclusiveRange: (lowerBound: 1, upperBound: 10))
    var moves: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Find checkmate in up to \(\.$moves) moves")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard Settings.shared.screenMode != "never" else {
            let disabled = "Screen reading is turned off in Alfred's Settings, master."
            ActionLogStore.shared.record(tool: "find_checkmate", outcome: .failed, code: "no_access")
            return .result(value: disabled, dialog: "\(disabled)")
        }
        // Siri also runs this on a locked iPhone, where anyone could be asking.
        guard !DeviceLock.isLocked else {
            ActionLogStore.shared.record(tool: "find_checkmate", outcome: .waited, code: "needs_approval")
            return .result(value: DeviceLock.line, dialog: "\(DeviceLock.line)")
        }
        let assistant = Assistant.shared
        let unasked = assistant.pilotActive
            ? "I haven't read the board, master. The pilot is at work; ask me again when it has finished."
            : "I haven't read the board, master. You've set me to ask every time, so please open Alfred and ask me there."
        // Running this is the owner asking for exactly this, so smart mode adds no sheet and leaves the game on screen.
        let ask = Settings.shared.approvalMode != "smart"
        var ready = !assistant.pilotActive
        if ask && ready {
            // Siri can run this before the app is active; a refusal then would not be the owner's.
            ready = await assistant.waitUntilActive() && !assistant.pilotOpen && assistant.consentPrompt == nil
        }
        guard ready else {
            let code = assistant.pilotActive || assistant.pilotOpen ? "pilot_open" : "needs_approval"
            ActionLogStore.shared.record(tool: "find_checkmate", outcome: .waited, code: code)
            return .result(value: unasked, dialog: "\(unasked)")
        }
        let backgrounds = assistant.backgroundCount
        let found = await ChessFlow.find(moves: moves) {
            if !ask { return true }
            return await Assistant.shared.requestConsent(
                title: "Read the chessboard on your screen?",
                message: "Alfred will capture the current shared screen or latest screenshot, send the image to \(LLM.company) to read the chess position, then calculate a forced mate.",
                approveTitle: "Share screen"
            )
        }
        guard let found else {
            if assistant.backgroundCount != backgrounds {
                ActionLogStore.shared.record(tool: "find_checkmate", outcome: .waited, code: "needs_approval")
                return .result(value: unasked, dialog: "\(unasked)")
            }
            let declined = "I haven't read the board, master. You didn't approve sharing the screen."
            ActionLogStore.shared.record(tool: "find_checkmate", outcome: .declined, code: "consent_denied")
            return .result(value: declined, dialog: "\(declined)")
        }
        ActionLogStore.shared.record(tool: "find_checkmate", outcome: found.boardRead ? .done : .failed, code: found.boardRead ? "ok" : "board_not_read")
        return .result(value: found.sentence, dialog: "\(found.sentence)")
    }
}
