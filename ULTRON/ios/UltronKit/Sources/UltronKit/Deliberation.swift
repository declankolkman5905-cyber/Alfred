import Foundation
import UltronFFI

/// An instruction for ULTRON to consider before acting.
public struct Proposal: Encodable, Sendable {
    public var proposalId: String
    public var subject: String
    public var tool: String
    public var action: Action

    public init(proposalId: String = UUID().uuidString.lowercased(), subject: String = "jarvis",
                tool: String, action: Action) {
        self.proposalId = proposalId; self.subject = subject; self.tool = tool; self.action = action
    }

    enum CodingKeys: String, CodingKey { case proposalId = "proposal_id", subject, tool, action }
}

/// Where evidence the app records came from.
public enum EvidenceSource: String, Sendable {
    case toolOutput = "tool_output", observation, document
}

/// One item of support for a concern.
public enum Evidence: Codable, Sendable, Equatable {
    /// Must quote a ledger entry word for word.
    case verifiedFact(quote: String, sourceId: String)
    /// Must cite ledger entries; shown as "not verified".
    case inference(statement: String, basedOn: [String])
    case uncertainty(statement: String)

    private enum Keys: String, CodingKey { case kind, quote, sourceId = "source_id", statement, basedOn = "based_on" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "verified_fact":
            self = .verifiedFact(quote: try c.decode(String.self, forKey: .quote),
                                 sourceId: try c.decode(String.self, forKey: .sourceId))
        case "inference":
            self = .inference(statement: try c.decode(String.self, forKey: .statement),
                              basedOn: try c.decode([String].self, forKey: .basedOn))
        case "uncertainty": self = .uncertainty(statement: try c.decode(String.self, forKey: .statement))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown evidence \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .verifiedFact(let quote, let source):
            try c.encode("verified_fact", forKey: .kind); try c.encode(quote, forKey: .quote)
            try c.encode(source, forKey: .sourceId)
        case .inference(let statement, let basedOn):
            try c.encode("inference", forKey: .kind); try c.encode(statement, forKey: .statement)
            try c.encode(basedOn, forKey: .basedOn)
        case .uncertainty(let statement):
            try c.encode("uncertainty", forKey: .kind); try c.encode(statement, forKey: .statement)
        }
    }
}

/// ULTRON's concern about an instruction (usually written by the model).
public struct Concern: Codable, Sendable {
    public var summary: String
    public var evidence: [Evidence]

    public init(summary: String, evidence: [Evidence] = []) { self.summary = summary; self.evidence = evidence }
}

/// How a deliberation ended.
public struct DebateOutcome: Decodable, Sendable {
    /// "proceed" or "cancel".
    public let finalPosition: String
    public let exchanges: Int
    public let closedByLimit: Bool

    public var proceeds: Bool { finalPosition == "proceed" }

    enum CodingKeys: String, CodingKey {
        case finalPosition = "final_position", exchanges, closedByLimit = "closed_by_limit"
    }
}

private struct Preview: Decodable {
    let classification: Classification
    let classificationSource: String
    enum CodingKeys: String, CodingKey { case classification, classificationSource = "classification_source" }
}

private struct Respond: Decodable {
    let closed: Bool
    let outcome: DebateOutcome?
}

private struct Accepted: Decodable { let outcome: DebateOutcome }

private let encoder = JSONEncoder()

/// The Human Reconsideration Protocol for one instruction: ULTRON may push
/// back up to three times, citing only evidence in its ledger; the owner
/// decides; carrying out "proceed" still needs the owner's token and goes
/// through Sentinel.
public final class Deliberation: @unchecked Sendable {
    private let handle: OpaquePointer
    private let kernel: UltronKernel
    /// How the kernel classifies the instruction.
    public let classification: Classification
    /// Ledger id of that classification, citable as evidence.
    public let classificationSource: String

    init(kernel: UltronKernel, proposal: Proposal) throws {
        let json = try encoder.encode(proposal)
        var out: UnsafeMutablePointer<UInt8>?
        var outLen = 0
        let h = withBytes(json) { ultron_deliberation_new(kernel.handle, $0, $1, &out, &outLen) }
        var reply = Data()
        if let out {
            reply = Data(bytes: out, count: outLen)
            ultron_bytes_free(out, outLen)
        }
        guard let h else { throw UltronError.invalidArgument(String(decoding: reply, as: UTF8.self)) }
        handle = h
        self.kernel = kernel
        do {
            let preview = try JSONDecoder().decode(Preview.self, from: reply)
            classification = preview.classification
            classificationSource = preview.classificationSource
        } catch {
            ultron_deliberation_free(h)
            throw error
        }
    }

    deinit { ultron_deliberation_free(handle) }

    private func call(_ json: Data,
                      _ fn: (OpaquePointer, UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, UnsafeMutablePointer<Int>) -> Int32) throws -> Data {
        let (code, data) = callOut { out, outLen in withBytes(json) { fn(handle, $0, $1, out, outLen) } }
        return try check(code, data)
    }

    /// Records something the app itself observed and returns its source
    /// id. Never pass model-written text here: the ledger is what keeps
    /// the model from inventing evidence.
    public func record(_ source: EvidenceSource, _ content: String) throws -> String {
        let json = try JSONSerialization.data(withJSONObject: ["kind": source.rawValue, "content": content])
        let reply = try JSONSerialization.jsonObject(with: try call(json, ultron_deliberation_record)) as? [String: Any]
        guard let id = reply?["source_id"] as? String else { throw UltronError.internalError("unexpected reply") }
        return id
    }

    /// Raises a concern and returns the text to show or speak. Throws
    /// `.invalidArgument("quote_not_in_source")` and similar if the
    /// evidence does not check out against the ledger.
    public func challenge(_ concern: Concern) throws -> String {
        try challenge(json: try encoder.encode(concern))
    }

    /// As `challenge(_:)`, for a concern exactly as the model wrote it.
    public func challenge(json: Data) throws -> String {
        let reply = try JSONSerialization.jsonObject(with: try call(json, ultron_deliberation_challenge)) as? [String: Any]
        guard let text = reply?["text"] as? String else { throw UltronError.internalError("unexpected reply") }
        return text
    }

    /// Records the owner's answer. Returns the outcome if this closed the
    /// debate (a cancel, or the third exchange).
    public func respond(proceed: Bool, reason: String) throws -> DebateOutcome? {
        let json = try JSONSerialization.data(withJSONObject: ["decision": proceed ? "proceed" : "cancel", "reason": reason])
        return try JSONDecoder().decode(Respond.self, from: try call(json, ultron_deliberation_respond)).outcome
    }

    /// ULTRON stops debating and accepts the owner's position.
    public func accept() throws -> DebateOutcome {
        let (code, data) = callOut { out, outLen in ultron_deliberation_accept(handle, out, outLen) }
        return try JSONDecoder().decode(Accepted.self, from: try check(code, data)).outcome
    }

    /// Carries out a closed deliberation with the owner's token.
    @discardableResult
    public func carryOut(token: String, input: Data = Data()) throws -> Data {
        let t = Data(token.utf8)
        let (code, data) = callOut { out, outLen in
            withBytes(t) { tp, tn in withBytes(input) { ip, inLen in
                ultron_deliberation_carry_out(kernel.handle, handle, tp, tn, ip, inLen, out, outLen)
            } }
        }
        return try check(code, data)
    }
}

extension UltronKernel {
    /// Starts the reconsideration protocol for an instruction.
    public func deliberate(_ proposal: Proposal) throws -> Deliberation {
        try Deliberation(kernel: self, proposal: proposal)
    }
}
