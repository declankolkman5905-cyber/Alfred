import AppIntents

// MARK: - "Find Checkmate" for Siri, Shortcuts and the Action button

/// Runs without opening the app: the screen comes from the broadcast's App Group
/// frame (or the latest screenshot), so nothing here needs the foreground or UI state.
struct FindCheckmateIntent: AppIntent {
    static var title: LocalizedStringResource = "Find Checkmate"
    static var description = IntentDescription("Reads the chess board on your screen and looks for a forced mate.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Moves", default: 5, inclusiveRange: (lowerBound: 1, upperBound: 10))
    var moves: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Find checkmate in up to \(\.$moves) moves")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let sentence = await ChessFlow.find(moves: moves)
        return .result(value: sentence, dialog: "\(sentence)")
    }
}
