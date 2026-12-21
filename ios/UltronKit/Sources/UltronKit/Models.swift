import Foundation

/// How a file write treats an existing file.
public enum WriteMode: String, Codable, Sendable {
    case createNew = "create_new"
    case overwrite
    case append
}

/// Consequence tier. A token's ceiling is the highest tier it may authorize.
public enum Tier: String, Codable, Sendable, Comparable {
    case t0 = "T0", t1 = "T1", t2 = "T2", t3 = "T3"

    public static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }
}

/// An action the agent proposes. Encodes exactly like the Rust kernel's
/// `Action` (`{"kind": "file_read", "path": ...}`).
public enum Action: Equatable, Sendable {
    case fileRead(path: String)
    case fileWrite(path: String, mode: WriteMode)
    case fileDelete(path: String)
    case networkConnect(host: String, port: UInt16)
    case processExecute(executable: String, args: [String])
}

extension Action: Codable {
    private enum Keys: String, CodingKey { case kind, path, mode, host, port, executable, args }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "file_read": self = .fileRead(path: try c.decode(String.self, forKey: .path))
        case "file_write":
            self = .fileWrite(path: try c.decode(String.self, forKey: .path),
                              mode: try c.decode(WriteMode.self, forKey: .mode))
        case "file_delete": self = .fileDelete(path: try c.decode(String.self, forKey: .path))
        case "network_connect":
            self = .networkConnect(host: try c.decode(String.self, forKey: .host),
                                   port: try c.decode(UInt16.self, forKey: .port))
        case "process_execute":
            self = .processExecute(executable: try c.decode(String.self, forKey: .executable),
                                   args: try c.decode([String].self, forKey: .args))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown action \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .fileRead(let path):
            try c.encode("file_read", forKey: .kind); try c.encode(path, forKey: .path)
        case .fileWrite(let path, let mode):
            try c.encode("file_write", forKey: .kind); try c.encode(path, forKey: .path); try c.encode(mode, forKey: .mode)
        case .fileDelete(let path):
            try c.encode("file_delete", forKey: .kind); try c.encode(path, forKey: .path)
        case .networkConnect(let host, let port):
            try c.encode("network_connect", forKey: .kind); try c.encode(host, forKey: .host); try c.encode(port, forKey: .port)
        case .processExecute(let exe, let args):
            try c.encode("process_execute", forKey: .kind); try c.encode(exe, forKey: .executable); try c.encode(args, forKey: .args)
        }
    }
}

/// Kernel configuration (see `ultron.h`).
public struct KernelConfiguration: Codable, Sendable {
    public var workspaceRoots: [String]
    public var trustedOwnerKeys: [String]
    public var forbiddenPrefixes: [String] = []
    /// Always false on iPhone: apps cannot spawn processes.
    public var allowProcessExecution = false
    public var pdpTimeoutMs: UInt64 = 1_000
    public var maxTokenLifetimeSecs: UInt64 = 3_600
    public var builtinFileTools = false
    public var maxReadBytes: UInt64 = 16 << 20
    /// Absolute path to a durable token-state journal inside a private directory.
    /// Set this on iPhone to prevent token replay across app launches.
    public var tokenStatePath: String?

    public init(workspaceRoots: [String], trustedOwnerKeys: [String], forbiddenPrefixes: [String] = [],
                builtinFileTools: Bool = false, tokenStatePath: String? = nil) {
        self.workspaceRoots = workspaceRoots
        self.trustedOwnerKeys = trustedOwnerKeys
        self.forbiddenPrefixes = forbiddenPrefixes
        self.builtinFileTools = builtinFileTools
        self.tokenStatePath = tokenStatePath
    }

    enum CodingKeys: String, CodingKey {
        case workspaceRoots = "workspace_roots", trustedOwnerKeys = "trusted_owner_keys"
        case forbiddenPrefixes = "forbidden_prefixes", allowProcessExecution = "allow_process_execution"
        case pdpTimeoutMs = "pdp_timeout_ms", maxTokenLifetimeSecs = "max_token_lifetime_secs"
        case builtinFileTools = "builtin_file_tools", maxReadBytes = "max_read_bytes"
        case tokenStatePath = "token_state_path"
    }
}

/// A request to run a tool under a capability token.
public struct ExecuteRequest: Encodable, Sendable {
    public var subject: String
    public var tool: String
    public var action: Action
    public var token: String

    public init(subject: String, tool: String, action: Action, token: String) {
        self.subject = subject; self.tool = tool; self.action = action; self.token = token
    }
}

/// What the owner signs.
public struct IssueRequest: Encodable, Sendable {
    public var subject: String
    public var tool: String
    public var action: Action
    public var ceiling: Tier
    public var notBefore: UInt64
    public var expiresAt: UInt64

    public init(subject: String, tool: String, action: Action, ceiling: Tier, notBefore: UInt64, expiresAt: UInt64) {
        self.subject = subject; self.tool = tool; self.action = action
        self.ceiling = ceiling; self.notBefore = notBefore; self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case subject, tool, action, ceiling, notBefore = "not_before", expiresAt = "expires_at"
    }
}

/// What a tool receives after the kernel has authorized the call.
public struct ToolInvocation: Decodable, Sendable {
    public let tool: String
    public let subject: String
    public let action: Action
    public let tier: Tier
    public let requestId: String
    public let decisionId: String
    public let tokenId: String

    enum CodingKeys: String, CodingKey {
        case tool, subject, action, tier, requestId = "request_id", decisionId = "decision_id", tokenId = "token_id"
    }
}

/// Classification preview (authorizes nothing).
public struct Classification: Decodable, Sendable {
    public let classified: Bool
    public let tier: Tier?
    public let reversibility: String?
    public let reasons: [String]?
    public let reason: String?
}

/// Result of a forced-mate search.
public struct MateResult: Decodable, Sendable {
    public let outcome: String
    public let moves: Int?
    public let method: String?
    public let noMateBelow: Int?
    public let within: Int?
    public let lineUci: [String]
    public let lineSan: [String]
    public let nodes: UInt64
    public let notes: [String]
    public let fen: String
    /// The wall-clock limit the kernel applied, in milliseconds.
    public let timeLimitMs: Int?

    enum CodingKeys: String, CodingKey {
        case outcome, moves, method, noMateBelow = "no_mate_below", within
        case lineUci = "line_uci", lineSan = "line_san", nodes, notes, fen
        case timeLimitMs = "time_limit_ms"
    }

    /// A sentence for Jarvis to speak. Starts with the side to move (from the
    /// FEN) when there is one, and says moves as words for text-to-speech.
    public var spoken: String {
        let sideFirst = Self.sideToMove(fen: fen)
        let prefix = sideFirst.map { "\($0) to move. " } ?? ""
        switch outcome {
        case "mate":
            let shortest = method == "full_width" ? "" : " (a shorter quiet mate was not ruled out)"
            var sentence = "\(prefix)Forced mate in \(moves ?? 0)\(shortest)."
            for (index, san) in lineSan.enumerated() {
                let words = Self.spokenMove(san)
                if let sideFirst {
                    let side = (index % 2 == 0) == (sideFirst == "White") ? "White" : "Black"
                    sentence += " \(side): \(words)."
                } else {
                    sentence += " \(words)."
                }
            }
            return sentence
        case "no_mate": return "\(prefix)There is no forced mate within \(within ?? 0) moves."
        case "already_checkmate": return "\(prefix)That position is already checkmate."
        case "stalemate": return "\(prefix)That position is stalemate."
        default: return "\(prefix)I could not settle it within my search budget; no mate in fewer than \(noMateBelow ?? 1) moves."
        }
    }

    /// "White" or "Black" from the FEN's second field, else nil.
    static func sideToMove(fen: String) -> String? {
        let fields = fen.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 2 else { return nil }
        switch fields[1] {
        case "w": return "White"
        case "b": return "Black"
        default: return nil
        }
    }

    private static let pieceNames: [Character: String] = [
        "K": "King", "Q": "Queen", "R": "Rook", "B": "Bishop", "N": "Knight",
    ]

    /// One SAN move as words for text-to-speech, e.g. "Qxf7#" becomes
    /// "Queen takes f7, checkmate". Text that is not SAN comes back as is.
    static func spokenMove(_ san: String) -> String {
        var body = Substring(san.trimmingCharacters(in: .whitespaces))
        while let last = body.last, "!?".contains(last) { body = body.dropLast() }
        var suffix = ""
        if body.last == "+" { suffix = ", check"; body = body.dropLast() }
        else if body.last == "#" { suffix = ", checkmate"; body = body.dropLast() }

        if body == "O-O" { return "castles kingside" + suffix }
        if body == "O-O-O" { return "castles queenside" + suffix }

        var promotion = ""
        if body.count > 2, body.dropLast().last == "=", let piece = body.last.flatMap({ pieceNames[$0] }) {
            promotion = ", promotes to \(piece)"
            body = body.dropLast(2)
        }
        guard let first = body.first, body.count >= 2 else { return san }
        let squareFile = Set("abcdefgh"), squareRank = Set("12345678")
        var rest = body.dropFirst()
        let destination = String(body.suffix(2))
        guard let dFile = destination.first, let dRank = destination.last,
              squareFile.contains(dFile), squareRank.contains(dRank) else { return san }

        if let piece = pieceNames[first] {
            rest = rest.dropLast(2)
            let captures = rest.last == "x"
            if captures { rest = rest.dropLast() }
            var from = ""
            switch rest.count {
            case 0: break
            case 1:
                guard let c = rest.first else { break }
                if squareFile.contains(c) { from = " from the \(c)-file" }
                else if squareRank.contains(c) { from = " from rank \(c)" }
                else { return san }
            case 2:
                guard squareFile.contains(rest.first!), squareRank.contains(rest.last!) else { return san }
                from = " from \(rest)"
            default: return san
            }
            let verb = captures ? "takes" : "to"
            return "\(piece)\(from) \(verb) \(destination)" + promotion + suffix
        }
        guard squareFile.contains(first) else { return san }
        // Pawn: "e4", or a capture "exd5" said from the pawn's file.
        let pawn = body.dropLast(2)
        if pawn.isEmpty { return "pawn to \(destination)" + promotion + suffix }
        if pawn.count == 2, pawn.last == "x" { return "\(first)-pawn takes \(destination)" + promotion + suffix }
        return san
    }
}
