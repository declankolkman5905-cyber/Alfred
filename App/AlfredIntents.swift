import AppIntents

// MARK: - "Find Checkmate" for Siri, Shortcuts and the Action button

/// Opens Alfred so the owner can approve screen sharing before any frame is captured
/// or sent to the configured AI provider. Declined or unavailable UI fails closed.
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
            return .result(value: disabled, dialog: "\(disabled)")
        }
        let assistant = Assistant.shared
        let unasked = "I haven't read the board, master. I need you to open Alfred to approve that, then ask me again."
        // Running this is the owner asking for exactly this, so smart mode adds no sheet and leaves the game on screen.
        let ask = Settings.shared.approvalMode != "smart"
        var ready = !assistant.pilotActive
        if ask && ready {
            // Siri can run this before the app is active; a refusal then would not be the owner's.
            ready = await assistant.waitUntilActive() && !assistant.pilotOpen && assistant.consentPrompt == nil
        }
        guard ready else { return .result(value: unasked, dialog: "\(unasked)") }
        let backgrounds = assistant.backgroundCount
        let sentence = await ChessFlow.find(moves: moves) {
            if !ask { return true }
            return await Assistant.shared.requestConsent(
                title: "Read the chessboard on your screen?",
                message: "Alfred will capture the current shared screen or latest screenshot, send the image to your configured AI provider to read the chess position, then calculate a forced mate.",
                approveTitle: "Share screen"
            )
        }
        guard let sentence else {
            if assistant.backgroundCount != backgrounds { return .result(value: unasked, dialog: "\(unasked)") }
            let declined = "I haven't read the board, master. You didn't approve sharing the screen."
            return .result(value: declined, dialog: "\(declined)")
        }
        return .result(value: sentence, dialog: "\(sentence)")
    }
}
