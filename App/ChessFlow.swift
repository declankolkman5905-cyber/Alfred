import Foundation
import UltronKit

/// "Find checkmate": read a position from the screen, then prove a forced mate.
enum ChessFlow {
    /// Every entry point must provide a successful approval before this function can capture a
    /// screen or send it to the configured AI provider. A nil result means the owner declined;
    /// `boardRead` is false when the sentence only says why there was no position to search.
    static func find(moves: Int, authorize: () async -> Bool,
                     grab: () async -> ScreenGrab.Grab = { await ScreenGrab.get() }) async -> (sentence: String, boardRead: Bool)? {
        guard await authorize() else { return nil }
        return await findAfterApproval(moves: moves, grab: grab)
    }

    private static func findAfterApproval(moves: Int, grab: () async -> ScreenGrab.Grab) async -> (sentence: String, boardRead: Bool) {
        let depth = min(max(moves, 1), ChessReply.maxDepth)
        let seen = await grab()
        guard !seen.pictures.isEmpty else {
            return ("I can't see a chessboard. " + (await SharedScreen.state.line), false)
        }
        // Seen before Alfred was opened, the board may have changed since; a screenshot is dated in `said`.
        if await SharedScreen.isLive, seen.said != nil, seen.age > 120 {
            return ("My last view of your board is \(ShareState.age(seen.age)) old. Please show me the board again, and ask me by name while it is on the screen.", false)
        }
        let unreadable = "I couldn't read the board clearly. Make the board fill the screen and ask me by name while it is there."
        var solved: MateResult?
        // The newest picture first; when Alfred is in front that may be the Home Screen, so then the one before.
        for picture in seen.pictures where solved == nil {
            guard let image = ScreenGrab.input(picture) else { continue }
            let reply: String
            do {
                reply = try await LLM.ask(ChessVision.fenPrompt, image: image, system: "You read chess positions from images exactly.")
            } catch let e as JarvisError {
                return (e.message, false)
            } catch {
                return (error.localizedDescription, false)
            }
            solved = try? await Task.detached {
                try ChessVision.solve(modelReply: reply, maxMoves: UInt8(depth),
                                      timeLimit: TimeInterval(ChessReply.timeLimitSeconds))
            }.value
        }
        guard let result = solved else { return (unreadable, false) }
        let limitNote = "stopped at the time limit"
        let timedOut = result.notes.contains { $0.contains(limitNote) }
        let status: ChessStatus = result.outcome == "mate" ? .mate : result.outcome == "no_mate" ? .noMate : .other
        let notes = result.notes.filter { !$0.contains(limitNote) }
        return ((seen.said.map { $0 + " " } ?? "") + ChessReply.compose(status: status, requestedDepth: moves, searchedDepth: depth, timedOut: timedOut,
                                   spoken: ([result.spoken] + notes).joined(separator: " ")), true)
    }
}
