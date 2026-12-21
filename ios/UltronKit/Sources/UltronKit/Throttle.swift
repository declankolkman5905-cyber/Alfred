import Foundation
import UltronFFI

/// The four hard limits on the app's model calls.
public struct ThrottleLimits: Codable, Sendable {
    public var maxContextTokens: UInt64
    public var maxVramMb: UInt64
    public var maxAgentSlots: UInt64
    /// Spend allowed per rolling window, in millionths of a dollar.
    public var maxSpendMicros: UInt64
    public var spendWindowSecs: UInt64
    /// Optional canonical file path for spend history that survives app restarts.
    /// The parent directory must already exist with mode 0700.
    public var spendStatePath: String?

    public init(maxContextTokens: UInt64, maxVramMb: UInt64 = 0, maxAgentSlots: UInt64,
                maxSpendMicros: UInt64, spendWindowSecs: UInt64, spendStatePath: String? = nil) {
        self.maxContextTokens = maxContextTokens; self.maxVramMb = maxVramMb
        self.maxAgentSlots = maxAgentSlots; self.maxSpendMicros = maxSpendMicros
        self.spendWindowSecs = spendWindowSecs
        self.spendStatePath = spendStatePath
    }

    enum CodingKeys: String, CodingKey {
        case maxContextTokens = "max_context_tokens", maxVramMb = "max_vram_mb"
        case maxAgentSlots = "max_agent_slots", maxSpendMicros = "max_spend_micros"
        case spendWindowSecs = "spend_window_secs", spendStatePath = "spend_state_path"
    }
}

/// An amount of each limited resource.
public struct ResourceAmounts: Codable, Sendable, Equatable {
    public var contextTokens: UInt64 = 0
    public var vramMb: UInt64 = 0
    public var agentSlots: UInt64 = 0
    public var spendMicros: UInt64 = 0

    public init(contextTokens: UInt64 = 0, vramMb: UInt64 = 0, agentSlots: UInt64 = 0, spendMicros: UInt64 = 0) {
        self.contextTokens = contextTokens; self.vramMb = vramMb
        self.agentSlots = agentSlots; self.spendMicros = spendMicros
    }

    enum CodingKeys: String, CodingKey {
        case contextTokens = "context_tokens", vramMb = "vram_mb", agentSlots = "agent_slots"
        case spendMicros = "spend_micros"
    }
}

/// Current accounting.
public struct ThrottleUsage: Decodable, Sendable {
    public let contextTokens: UInt64
    public let vramMb: UInt64
    public let agentSlots: UInt64
    public let reservedSpendMicros: UInt64
    public let windowSpendMicros: UInt64
    public let circuitOpen: Bool
    public let activeReservations: Int

    enum CodingKeys: String, CodingKey {
        case contextTokens = "context_tokens", vramMb = "vram_mb", agentSlots = "agent_slots"
        case reservedSpendMicros = "reserved_spend_micros", windowSpendMicros = "window_spend_micros"
        case circuitOpen = "circuit_open", activeReservations = "active_reservations"
    }
}

private let encoder = JSONEncoder()

/// Hard limits for model calls: reserve before a call, settle with the
/// real cost after it. Spending more than reserved, or past the window
/// limit, opens a circuit breaker that only the owner can reset.
/// Set ThrottleLimits.spendStatePath to persist spend and breaker state across
/// restarts. Without it, the spend window starts empty on each launch.
public final class UltronThrottle: @unchecked Sendable {
    private let handle: OpaquePointer

    public init(limits: ThrottleLimits) throws {
        let json = try encoder.encode(limits)
        var err: UnsafeMutablePointer<UInt8>?
        var errLen = 0
        let h = withBytes(json) { ultron_throttle_new($0, $1, &err, &errLen) }
        var message = ""
        if let err {
            message = String(decoding: Data(bytes: err, count: errLen), as: UTF8.self)
            ultron_bytes_free(err, errLen)
        }
        guard let h else { throw UltronError.configuration(message) }
        handle = h
    }

    deinit { ultron_throttle_free(handle) }

    private func call(_ body: [String: Any],
                      _ fn: (OpaquePointer, UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, UnsafeMutablePointer<Int>) -> Int32) throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: body)
        let (code, data) = callOut { out, outLen in withBytes(json) { fn(handle, $0, $1, out, outLen) } }
        return try check(code, data)
    }

    private func object(_ data: Data) throws -> [String: Any] {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UltronError.internalError("unexpected reply")
        }
        return o
    }

    /// Registers an agent and returns its lease number. Registering the
    /// same name again supersedes the earlier lease.
    public func registerAgent(_ name: String) throws -> UInt64 {
        let n = Data(name.utf8)
        let (code, data) = callOut { out, outLen in withBytes(n) { ultron_throttle_register_agent(handle, $0, $1, out, outLen) } }
        guard let lease = (try object(try check(code, data)))["lease"] as? UInt64 else {
            throw UltronError.internalError("unexpected reply")
        }
        return lease
    }

    /// Reserves resources for one call, all or nothing. Throws
    /// `.limitExceeded` (for example `spend_exhausted`) and changes nothing
    /// if any limit would be passed. `requestKey` must be unique per lease.
    public func reserve(lease: UInt64, requestKey: UInt64, amounts: ResourceAmounts) throws -> UInt64 {
        let a = try JSONSerialization.jsonObject(with: try encoder.encode(amounts))
        let reply = try object(try call(["lease": lease, "request_key": requestKey, "amounts": a], ultron_throttle_reserve))
        guard let id = reply["reservation"] as? UInt64 else { throw UltronError.internalError("unexpected reply") }
        return id
    }

    /// Records what the call really cost. Returns true if this opened the
    /// circuit breaker.
    @discardableResult
    public func settle(lease: UInt64, reservation: UInt64, actualSpendMicros: UInt64) throws -> Bool {
        let reply = try object(try call(["lease": lease, "reservation": reservation,
                                         "actual_spend_micros": actualSpendMicros], ultron_throttle_settle))
        return reply["circuit_open"] as? Bool ?? true
    }

    /// Releases a reservation whose call did not happen.
    public func release(lease: UInt64, reservation: UInt64) throws {
        _ = try call(["lease": lease, "reservation": reservation], ultron_throttle_release)
    }

    /// For a task that ended without cleaning up: retires its lease and
    /// frees what it held.
    @discardableResult
    public func reclaim(lease: UInt64) throws -> ResourceAmounts {
        let (code, data) = callOut { out, outLen in ultron_throttle_reclaim(handle, lease, out, outLen) }
        return try JSONDecoder().decode(ResourceAmounts.self, from: try check(code, data))
    }

    public func usage() throws -> ThrottleUsage {
        let (code, data) = callOut { out, outLen in ultron_throttle_usage(handle, out, outLen) }
        return try JSONDecoder().decode(ThrottleUsage.self, from: try check(code, data))
    }

    /// Owner action: closes the circuit breaker. Requires the owner to
    /// authenticate (Face ID) through `owner`.
    public func resetCircuit(owner: SeedProvider, reason: String = "Resume model calls after an overspend") throws {
        try owner.withSeed(reason: reason) { _ in
            _ = try check(ultron_throttle_reset_circuit(handle), Data())
        }
    }
}
