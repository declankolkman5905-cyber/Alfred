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

    public init(workspaceRoots: [String], trustedOwnerKeys: [String], forbiddenPrefixes: [String] = [],
                builtinFileTools: Bool = false) {
        self.workspaceRoots = workspaceRoots
        self.trustedOwnerKeys = trustedOwnerKeys
        self.forbiddenPrefixes = forbiddenPrefixes
        self.builtinFileTools = builtinFileTools
    }

    enum CodingKeys: String, CodingKey {
        case workspaceRoots = "workspace_roots", trustedOwnerKeys = "trusted_owner_keys"
        case forbiddenPrefixes = "forbidden_prefixes", allowProcessExecution = "allow_process_execution"
        case pdpTimeoutMs = "pdp_timeout_ms", maxTokenLifetimeSecs = "max_token_lifetime_secs"
        case builtinFileTools = "builtin_file_tools", maxReadBytes = "max_read_bytes"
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

    enum CodingKeys: String, CodingKey {
        case outcome, moves, method, noMateBelow = "no_mate_below", within
        case lineUci = "line_uci", lineSan = "line_san", nodes, notes, fen
    }

    /// A sentence for Jarvis to speak.
    public var spoken: String {
        switch outcome {
        case "mate":
            let line = lineSan.joined(separator: " ")
            let shortest = method == "full_width" ? "" : " (a shorter quiet mate was not ruled out)"
            return "Forced mate in \(moves ?? 0): \(line)\(shortest)."
        case "no_mate": return "There is no forced mate within \(within ?? 0) moves."
        case "already_checkmate": return "That position is already checkmate."
        case "stalemate": return "That position is stalemate."
        default: return "I could not settle it within my search budget; no mate in fewer than \(noMateBelow ?? 1) moves."
        }
    }
}
