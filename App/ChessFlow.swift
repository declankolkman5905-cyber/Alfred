import Foundation
import UltronKit

/// "Find checkmate": read a position from the screen, then prove a forced mate.
enum ChessFlow {
    /// Every entry point must provide a successful approval before this function can capture a
    /// screen or send it to the configured AI provider. A nil result means the owner declined;
    /// `boardRead` is false when the sentence only says why there was no position to search.
    static func find(moves: Int, authorize: () async -> Bool,
                     grab: () async -> ImageInput? = { await ScreenGrab.get().0 }) async -> (sentence: String, boardRead: Bool)? {
        guard await authorize() else { return nil }
        return await findAfterApproval(moves: moves, grab: grab)
    }

    private static func findAfterApproval(moves: Int, grab: () async -> ImageInput?) async -> (sentence: String, boardRead: Bool) {
        let depth = min(max(moves, 1), ChessReply.maxDepth)
        // A shared-screen frame between 10 and 20 seconds old is still handed out by ScreenGrab;
        // it is too stale to prove a mate from, so ask for the board again.
        if SharedScreen.latestFrame(maxAge: 20) != nil && SharedScreen.latestFrame(maxAge: 10) == nil {
            return ("That view of your screen is a little old. Please show me the board again.", false)
        }
        guard let image = await grab() else {
            return ("I can't see your screen. Start screen sharing or take a screenshot first.", false)
        }
        let unreadable = "I couldn't read the board clearly. Make the board fill the screen and try again."
        let reply: String
        do {
            reply = try await LLM.ask(ChessVision.fenPrompt, image: image, system: "You read chess positions from images exactly.")
        } catch let e as JarvisError {
            return (e.message, false)
        } catch {
            return (error.localizedDescription, false)
        }
        let result: MateResult
        do {
            result = try await Task.detached {
                try ChessVision.solve(modelReply: reply, maxMoves: UInt8(depth),
                                      timeLimit: TimeInterval(ChessReply.timeLimitSeconds))
            }.value
        } catch {
            return (unreadable, false)
        }
        let limitNote = "stopped at the time limit"
        let timedOut = result.notes.contains { $0.contains(limitNote) }
        let status: ChessStatus = result.outcome == "mate" ? .mate : result.outcome == "no_mate" ? .noMate : .other
        let notes = result.notes.filter { !$0.contains(limitNote) }
        return (ChessReply.compose(status: status, requestedDepth: moves, searchedDepth: depth, timedOut: timedOut,
                                   spoken: ([result.spoken] + notes).joined(separator: " ")), true)
    }
}
