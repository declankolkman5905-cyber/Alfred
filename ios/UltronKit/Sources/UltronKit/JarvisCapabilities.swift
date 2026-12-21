import Foundation

/// The symlink-free absolute path of an existing file or directory, or nil.
///
/// The kernel refuses any path containing a symlink, and on Apple platforms
/// `/var` and `/tmp` are symlinks into `/private`. So workspace roots and
/// container paths must be passed in this form. `URL.resolvingSymlinksInPath()`
/// is not a substitute: it strips a leading `/private`, which puts the
/// `/var` symlink back.
public func canonicalFilePath(_ url: URL) -> String? {
    guard let resolved = realpath(url.path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}

/// Screen frames from the "Jarvis Screen" ReplayKit broadcast extension,
/// which writes into the shared App Group container. Reading a frame is a
/// `files.read` action inside that container (a T0 workspace read), so it
/// still needs a capability token.
public struct ScreenFrames: Sendable {
    public static let defaultAppGroup = "group.com.myjarvis.app"
    public let container: URL
    /// Path of the newest frame relative to the container. It must match
    /// what the Jarvis broadcast extension's SampleHandler writes; that name
    /// could not be read from the compiled IPA, so there is no default.
    public let latestFrameRelativePath: String

    public init(container: URL, latestFrameRelativePath: String) {
        self.container = container
        self.latestFrameRelativePath = latestFrameRelativePath
    }

    /// The App Group container on device, or nil if the entitlement is missing.
    public static func shared(appGroup: String = defaultAppGroup,
                              latestFrameRelativePath: String) -> ScreenFrames? {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup),
              let path = canonicalFilePath(url) else { return nil }
        return ScreenFrames(container: URL(fileURLWithPath: path, isDirectory: true),
                            latestFrameRelativePath: latestFrameRelativePath)
    }

    public var latestFramePath: String { container.appendingPathComponent(latestFrameRelativePath).path }

    /// The action that reads the newest frame through the kernel.
    public var readLatestFrame: Action { .fileRead(path: latestFramePath) }
}

/// "Jarvis, find checkmate in 5": a vision model turns the screenshot into
/// FEN; the kernel's solver then proves (or refutes) the mate.
public enum ChessVision {
    /// Prompt for a vision-capable model. The reply must be one FEN line.
    public static let fenPrompt = """
    You are reading a chess position from a screenshot. Reply with exactly one line containing the \
    position in FEN: piece placement, side to move, castling rights, en passant square, halfmove clock, \
    fullmove number. If the side to move is not indicated, assume the side shown at the bottom of the \
    board is to move. If you cannot read the board with certainty, reply UNREADABLE.
    """

    /// Validates the model's reply and runs the forced-mate search. The FEN
    /// may sit anywhere in the reply (see `extractFEN`).
    public static func solve(modelReply: String, maxMoves: UInt8 = 5, nodeBudget: UInt64 = 2_000_000,
                             timeLimit: TimeInterval = 20) throws -> MateResult {
        let fen = try extractFEN(from: modelReply)
        return try Ultron.solveMate(fen: fen, maxMoves: maxMoves, nodeBudget: nodeBudget, timeLimit: timeLimit)
    }

    private static let fenPattern: NSRegularExpression = {
        let rank = "[pnbrqkPNBRQK1-8]+"
        let pattern = "(?<![A-Za-z0-9/])((?:\(rank)/){7}\(rank))\\s+([wb])\\s+(-|(?=[KQkq])K?Q?k?q?)\\s+(-|[a-h][36])"
            + "(?:[ \\t]+(\\d+)(?:[ \\t]+(\\d+))?)?(?![A-Za-z0-9/])"
        // The pattern is a constant, so a failure here is a programming error.
        return try! NSRegularExpression(pattern: pattern)
    }()

    /// The one FEN in a model reply: scans the whole text, ignoring quotes,
    /// backticks, a "FEN:" label and trailing punctuation. Missing move
    /// counters become " 0 1"; the counters must sit on the FEN's line and
    /// be at most 65535. Throws when the reply says UNREADABLE (the prompt's
    /// "not sure" answer, even if a guess follows), when there is no FEN, or
    /// when there are two different ones; identical repeats are fine.
    static func extractFEN(from modelReply: String) throws -> String {
        let text = modelReply
        if text.range(of: "\\bUNREADABLE\\b", options: [.regularExpression, .caseInsensitive]) != nil {
            throw UltronError.invalidArgument("the board could not be read")
        }
        let whole = NSRange(text.startIndex..., in: text)
        var found: [String] = []
        for match in fenPattern.matches(in: text, range: whole) {
            func group(_ i: Int) -> String? {
                guard let r = Range(match.range(at: i), in: text) else { return nil }
                return String(text[r])
            }
            guard let placement = group(1), let side = group(2), let castling = group(3), let passant = group(4),
                  placement.split(separator: "/").allSatisfy({ rankWidth($0) == 8 }) else { continue }
            let halfmove = group(5) ?? "0", fullmove = group(6) ?? "1"
            guard (Int(halfmove) ?? .max) <= 65535, (Int(fullmove) ?? .max) <= 65535 else { continue }
            let fen = "\(placement) \(side) \(castling) \(passant) \(halfmove) \(fullmove)"
            if !found.contains(fen) { found.append(fen) }
        }
        guard let first = found.first else { throw UltronError.invalidArgument("the board could not be read") }
        guard found.count == 1 else { throw UltronError.invalidArgument("the reply contained more than one position") }
        return first
    }

    private static func rankWidth(_ rank: Substring) -> Int {
        rank.reduce(0) { $0 + (Int(String($1)) ?? 1) }
    }
}
