import Foundation

/// How the mate search ended, as far as the spoken reply cares.
enum ChessStatus { case mate, noMate, other }

/// What Alfred says about a mate search. Pure: plain values in, one short plain reply out.
enum ChessReply {
    static let timeLimitSeconds = 20
    /// The deepest search the solver supports.
    static let maxDepth = 10

    static func word(_ n: Int) -> String {
        let words = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        return (1...words.count).contains(n) ? words[n - 1] : String(n)
    }

    static func compose(status: ChessStatus, requestedDepth: Int, searchedDepth: Int,
                        timedOut: Bool, spoken: String) -> String {
        var sentences: [String] = []
        if requestedDepth > searchedDepth {
            sentences.append("The most I can search is a mate in \(word(searchedDepth)), so I shall search that.")
        }
        if timedOut && status != .mate {
            // The spoken text would say there is no mate, which a timeout does not show.
            sentences.append("I couldn't find a forced mate in \(word(searchedDepth)) within twenty seconds.")
        } else {
            sentences.append(withoutFEN(spoken))
            if timedOut { sentences.append("The search ran out of time, so there may be a shorter mate.") }
        }
        sentences.append("This holds for the position as I read it; castling and en passant rights cannot be seen for certain from a screenshot.")
        return sentences.joined(separator: " ")
    }

    private static let fenPattern = "[pnbrqkPNBRQK1-8]+(?:/[pnbrqkPNBRQK1-8]+){7}(?:\\s+[wb]\\s+(?:-|[KQkq]+)\\s+(?:-|[a-h][36])(?:\\s+\\d+){0,2})?"

    /// A FEN read aloud is noise: drop any that reaches the reply.
    static func withoutFEN(_ text: String) -> String {
        text.replacingOccurrences(of: fenPattern, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
    }
}
