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

    /// Validates the model's reply and runs the forced-mate search.
    public static func solve(modelReply: String, maxMoves: UInt8 = 5,
                             nodeBudget: UInt64 = 2_000_000) throws -> MateResult {
        let line = modelReply.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard !line.isEmpty, line != "UNREADABLE" else {
            throw UltronError.invalidArgument("the board could not be read")
        }
        return try Ultron.solveMate(fen: line, maxMoves: maxMoves, nodeBudget: nodeBudget)
    }
}
