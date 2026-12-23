import Foundation

/// Why the meter refused.
public enum MeterError: Error, Equatable, Sendable {
    /// The owner has not entered a price for this model. Prices are never guessed.
    case noPrice(model: String)
    /// The call asks for more input tokens than one call may use.
    case inputTooLarge(tokens: UInt64, max: UInt64)
    /// The call asks for more output tokens than one call may use.
    case outputTooLarge(tokens: UInt64, max: UInt64)
    /// The circuit breaker is open: no calls until the owner resets it.
    case circuitOpen
    /// The throttle refused (for example `spend_exhausted`); nothing was reserved.
    case refused(reason: String)
    /// The cost does not fit in 64 bits.
    case overflow
    /// The ticket was already finished or abandoned, or is not from this meter.
    case unknownTicket
    case invalidSettings(String)
    case invalidPrice(String)
    /// A ledger line did not parse (1-based). The meter refuses to start rather than guess.
    case corruptLedger(line: Int)
    case ledger(String)
    /// A ledger line could not be written: a new call's hold line (the call
    /// is refused), or a line the meter holds in memory until it can write it
    /// (a finished call's spend, an abandoned call's release, the breaker
    /// opening; see `hasUnwrittenLines`), which refuses new calls meanwhile.
    case ledgerUnwritable
}

/// One model's prices, in micro-dollars per million tokens, as the owner
/// typed them from the provider's pricing page.
public struct ModelPrice: Codable, Sendable, Equatable {
    public var inputMicrosPerMillion: UInt64
    public var outputMicrosPerMillion: UInt64

    public init(inputMicrosPerMillion: UInt64, outputMicrosPerMillion: UInt64) {
        self.inputMicrosPerMillion = inputMicrosPerMillion
        self.outputMicrosPerMillion = outputMicrosPerMillion
    }
}

/// Model id to prices. There are no default prices: a model the owner has
/// not priced cannot be called. Zero is allowed (local models) when entered.
public struct PriceTable: Codable, Sendable, Equatable {
    /// Above this a price is taken to be a typo ($1,000 per million tokens).
    public static let maxPrice: UInt64 = 1_000_000_000
    public static let maxModelIdLength = 200

    public private(set) var prices: [String: ModelPrice] = [:]

    public init() {}

    public init(_ prices: [String: ModelPrice]) throws {
        for (model, price) in prices { try set(model, price) }
    }

    public init(from decoder: Decoder) throws {
        try self.init(try decoder.singleValueContainer().decode([String: ModelPrice].self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(prices)
    }

    public mutating func set(_ model: String, _ price: ModelPrice) throws {
        guard (1...Self.maxModelIdLength).contains(model.count) else {
            throw MeterError.invalidPrice("model id must be 1-\(Self.maxModelIdLength) characters")
        }
        guard price.inputMicrosPerMillion <= Self.maxPrice, price.outputMicrosPerMillion <= Self.maxPrice else {
            throw MeterError.invalidPrice("price for \(model) is above \(Self.maxPrice) micro-dollars per million tokens")
        }
        prices[model] = price
    }

    public func price(for model: String) -> ModelPrice? { prices[model] }
}

/// The owner's limits for cloud model calls.
public struct MeterSettings: Codable, Sendable, Equatable {
    /// Spend allowed per rolling window, in micro-dollars.
    public var capMicros: UInt64
    public var windowSecs: UInt64
    public var maxConcurrentCalls: UInt64
    public var maxInputTokens: UInt64
    public var maxOutputTokens: UInt64

    public init(capMicros: UInt64, windowSecs: UInt64, maxConcurrentCalls: UInt64,
                maxInputTokens: UInt64, maxOutputTokens: UInt64) throws {
        self.capMicros = capMicros; self.windowSecs = windowSecs
        self.maxConcurrentCalls = maxConcurrentCalls
        self.maxInputTokens = maxInputTokens; self.maxOutputTokens = maxOutputTokens
        try validate()
    }

    private enum Keys: String, CodingKey {
        case capMicros, windowSecs, maxConcurrentCalls, maxInputTokens, maxOutputTokens
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        try self.init(capMicros: try c.decode(UInt64.self, forKey: .capMicros),
                      windowSecs: try c.decode(UInt64.self, forKey: .windowSecs),
                      maxConcurrentCalls: try c.decode(UInt64.self, forKey: .maxConcurrentCalls),
                      maxInputTokens: try c.decode(UInt64.self, forKey: .maxInputTokens),
                      maxOutputTokens: try c.decode(UInt64.self, forKey: .maxOutputTokens))
    }

    public func validate() throws {
        guard capMicros > 0 else { throw MeterError.invalidSettings("cap must be above zero") }
        guard windowSecs >= 60 else { throw MeterError.invalidSettings("window must be at least 60 seconds") }
        guard (1...8).contains(maxConcurrentCalls) else {
            throw MeterError.invalidSettings("concurrent calls must be 1-8")
        }
        guard maxInputTokens > 0, maxOutputTokens > 0 else {
            throw MeterError.invalidSettings("per-call token limits must be above zero")
        }
        guard contextTokens != nil else { throw MeterError.invalidSettings("token limits too large") }
    }

    /// Throttle context limit: every concurrent call at its per-call maximum.
    var contextTokens: UInt64? {
        let (perCall, o1) = maxInputTokens.addingReportingOverflow(maxOutputTokens)
        let (all, o2) = perCall.multipliedReportingOverflow(by: maxConcurrentCalls)
        return o1 || o2 ? nil : all
    }
}

/// Tokens a provider reports for one call.
public struct TokenUsage: Sendable, Equatable {
    public var input: UInt64
    public var output: UInt64

    public init(input: UInt64, output: UInt64) { self.input = input; self.output = output }

    /// Gemini: `usageMetadata.promptTokenCount` and `candidatesTokenCount`.
    /// `thoughtsTokenCount` (thinking, billed as output; missing is 0, and if
    /// present, even as null, it must be a count) is added to output.
    /// `toolUsePromptTokenCount` (missing or null is 0) is added to input;
    /// `cachedContentTokenCount` is not, as `promptTokenCount` includes it.
    /// Any other value in these fields gives nil, which charges the worst case.
    public static func gemini(_ response: [String: Any]) -> TokenUsage? {
        guard let u = response["usageMetadata"] as? [String: Any],
              let prompt = count(u["promptTokenCount"]), let output = count(u["candidatesTokenCount"]),
              let toolUse = countOrZero(u["toolUsePromptTokenCount"]),
              let thoughts = countIfPresent(u["thoughtsTokenCount"]) else { return nil }
        return TokenUsage(input: saturatingSum([prompt, toolUse]), output: saturatingSum([output, thoughts]))
    }

    /// OpenAI-compatible: `usage.prompt_tokens` and `completion_tokens`.
    public static func openAI(_ response: [String: Any]) -> TokenUsage? {
        pair(response, "prompt_tokens", "completion_tokens")
    }

    /// Anthropic: input is `usage.input_tokens` + `cache_creation_input_tokens`
    /// + `cache_read_input_tokens`, all charged at the plain input price:
    /// cache reads really cost less and cache writes more. The app sends no
    /// `cache_control`, so both cache counts are normally 0. Output is
    /// `output_tokens`, which includes thinking.
    ///
    /// `input_tokens` must be a count (missing or null gives nil, which
    /// charges the worst case): a streaming `message_delta` usage can carry
    /// only `output_tokens`, and reading that as no input would leave the
    /// whole prompt uncharged. The cache counts may be missing or null (0).
    public static func anthropic(_ response: [String: Any]) -> TokenUsage? {
        guard let u = response["usage"] as? [String: Any], let output = count(u["output_tokens"]),
              let input = count(u["input_tokens"]) else { return nil }
        var inputs: [UInt64] = [input]
        for key in ["cache_creation_input_tokens", "cache_read_input_tokens"] {
            guard let tokens = countOrZero(u[key]) else { return nil }
            inputs.append(tokens)
        }
        return TokenUsage(input: saturatingSum(inputs), output: output)
    }

    public static func gemini(_ data: Data) -> TokenUsage? { object(data).flatMap(gemini) }
    public static func openAI(_ data: Data) -> TokenUsage? { object(data).flatMap(openAI) }
    public static func anthropic(_ data: Data) -> TokenUsage? { object(data).flatMap(anthropic) }

    private static func pair(_ response: [String: Any], _ inKey: String, _ outKey: String) -> TokenUsage? {
        guard let u = response["usage"] as? [String: Any],
              let input = count(u[inKey]), let output = count(u[outKey]) else { return nil }
        return TokenUsage(input: input, output: output)
    }

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Missing or JSON null is 0; anything else must be a count.
    private static func countOrZero(_ value: Any?) -> UInt64? {
        guard let value, !(value is NSNull) else { return 0 }
        return count(value)
    }

    /// Missing is 0; anything present (JSON null included) must be a count.
    private static func countIfPresent(_ value: Any?) -> UInt64? {
        value == nil ? 0 : count(value)
    }

    private static func saturatingSum(_ values: [UInt64]) -> UInt64 {
        values.reduce(0) { a, b in
            let (sum, overflow) = a.addingReportingOverflow(b)
            return overflow ? .max : sum
        }
    }

    /// A non-negative whole number; never a boolean.
    private static func count(_ value: Any?) -> UInt64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n as? UInt64
    }
}

/// A random 128-bit name for one `ModelMeter`, carried by its tickets.
struct MeterID: Sendable, Hashable {
    let high: UInt64
    let low: UInt64

    static func random() -> MeterID {
        var g = SystemRandomNumberGenerator()
        return MeterID(high: g.next(), low: g.next())
    }
}

/// Permission for one model call, from `ModelMeter.begin`.
public struct MeterTicket: Sendable, Hashable {
    let id: UInt64
    /// The meter that issued it; any other meter refuses it.
    let meter: MeterID
    public let model: String
    /// What was reserved: the most this call can cost within its token limits.
    public let worstCaseMicros: UInt64
}

public struct MeterStatus: Sendable, Equatable {
    /// Spent in the window, including what the ledger carried over at launch.
    public let windowSpendMicros: UInt64
    /// Reserved by calls in flight.
    public let reservedMicros: UInt64
    public let capMicros: UInt64
    public let circuitOpen: Bool
}

/// Unix seconds.
public typealias MeterClock = @Sendable () -> UInt64

/// The spend meter for every cloud model (and voice) call: a hard cap per
/// rolling window, built on `UltronThrottle`, with a ledger on disk so a
/// restart does not forget what was spent.
///
/// Around each call: `begin` before sending (reserves the worst case),
/// `finish` after a reply or a failure after sending (charges what was
/// used), `abandon` only if the request never left the device. An
/// overspend opens a circuit breaker that only the owner can reset; the
/// meter writes a trip line when it opens, so it stays open across a
/// restart until `resetCircuit` writes a reset marker.
///
/// Every call is on disk from `begin`: `begin` writes (and syncs) a hold
/// line, with the ticket's id and worst case, before it returns the
/// ticket; `finish` writes a spend line and `abandon` a release line, each
/// naming that ticket id, which settles the hold. If the app is killed (as
/// iOS often does to a backgrounded app during a long call) or crashes
/// between `begin` and `finish`, the next launch finds the hold unsettled
/// and charges its worst case.
///
/// At launch the meter sums, after the last reset marker and inside the
/// window, the ledger's spend entries and the worst case of every hold
/// without a spend or release for its ticket. If the sum is at or above
/// the cap, the breaker opens (and a trip line is written), so every call
/// is refused until the owner resets. A trip line after the last reset
/// marker, however old, also opens it. Otherwise the
/// sum is charged to the throttle as one spend made now: it then ages out
/// a full window from launch, not from when it was really spent, which is
/// conservative. The throttle ages spend by the system clock; `clock`
/// dates ledger entries and decides which count at launch.
///
/// The ledger is JSON Lines, one `{"t", "kind", "micros", "model"}` object
/// per line, of kind `hold`, `spend`, `release`, `trip` or `reset`, with
/// `"ticket"` (an id) on hold, release and spend lines written since holds
/// were added; it holds nothing else (no prompts,
/// replies or keys). Entries are never deleted. Ledgers written before
/// hold lines existed still load: their spend lines carry no ticket.
///
/// Use one meter per ledger file at a time: two meters on one file each
/// count only their own calls since launch.
public final class ModelMeter: @unchecked Sendable {
    public let settings: MeterSettings
    public let prices: PriceTable
    private let id = MeterID.random()
    private let ledger: Ledger
    private let clock: MeterClock
    private let lock = NSLock()
    // Guarded by `lock`. The throttle and lease are replaced by an owner reset.
    private var throttle: UltronThrottle
    private var lease: UInt64
    private var nextKey: UInt64 = 1
    private var open: [UInt64: OpenCall] = [:]
    /// Spend, release and trip lines that could not be written yet, oldest first.
    private var unwritten: [Ledger.Entry] = []
    /// Ledger spend at launch that reached the cap (counted in `status`).
    private var carriedOverCap: UInt64?
    /// The breaker is open: set by a trip line in the ledger (after the last
    /// reset marker) or by tripping now; only `resetCircuit` clears it.
    private var tripped = false

    /// A call between `begin` and `finish`/`abandon`, as the meter recorded it.
    private struct OpenCall {
        var reservation: UInt64
        /// The id its hold line carries in the ledger.
        let ledgerTicket: String
        let amounts: ResourceAmounts
        let price: ModelPrice
        let model: String
        let worstCaseMicros: UInt64
    }

    public init(settings: MeterSettings, prices: PriceTable, ledgerURL: URL,
                clock: @escaping MeterClock = { UInt64(Date().timeIntervalSince1970) }) throws {
        try settings.validate()
        self.settings = settings
        self.prices = prices
        self.clock = clock
        (throttle, lease) = try Self.makeThrottle(settings)
        ledger = try Ledger(url: ledgerURL)

        let loaded = try ledger.load(now: clock(), windowSecs: settings.windowSecs)
        let carried = loaded.spend
        tripped = loaded.tripped
        if carried >= settings.capMicros {
            carriedOverCap = carried
            if !tripped { trip() }
        } else if carried > 0 {
            let r = try throttle.reserve(lease: lease, requestKey: 0, amounts: ResourceAmounts(spendMicros: carried))
            try throttle.settle(lease: lease, reservation: r, actualSpendMicros: carried)
        }
    }

    /// A fresh throttle for `settings` and the meter's lease on it.
    private static func makeThrottle(_ settings: MeterSettings) throws -> (UltronThrottle, UInt64) {
        guard let context = settings.contextTokens else { throw MeterError.invalidSettings("token limits too large") }
        let throttle = try UltronThrottle(limits: ThrottleLimits(
            maxContextTokens: context, maxAgentSlots: settings.maxConcurrentCalls,
            maxSpendMicros: settings.capMicros, spendWindowSecs: settings.windowSecs))
        return (throttle, try throttle.registerAgent("jarvis-cloud-models"))
    }

    /// Reserves the worst case for one call and writes (and syncs) its hold
    /// line before returning the ticket. Throws `MeterError` and reserves
    /// nothing if the call may not go ahead; `.ledgerUnwritable` if the hold
    /// line, or a line held from an earlier call, cannot be written.
    public func begin(model: String, inputTokens: UInt64, maxOutputTokens: UInt64) throws -> MeterTicket {
        guard let price = prices.price(for: model) else { throw MeterError.noPrice(model: model) }
        guard inputTokens <= settings.maxInputTokens else {
            throw MeterError.inputTooLarge(tokens: inputTokens, max: settings.maxInputTokens)
        }
        guard maxOutputTokens <= settings.maxOutputTokens else {
            throw MeterError.outputTooLarge(tokens: maxOutputTokens, max: settings.maxOutputTokens)
        }
        guard let worst = Self.cost(TokenUsage(input: inputTokens, output: maxOutputTokens), price) else {
            throw MeterError.overflow
        }
        lock.lock(); defer { lock.unlock() }
        try writeUnwritten()
        // The throttle checks its breaker only for calls that cost something;
        // the meter refuses every call while it is open.
        let breakerOpen = try throttle.usage().circuitOpen
        if tripped || breakerOpen { throw MeterError.circuitOpen }
        let key = nextKey
        let amounts = ResourceAmounts(contextTokens: inputTokens + maxOutputTokens, agentSlots: 1, spendMicros: worst)
        let reservation: UInt64
        do {
            reservation = try throttle.reserve(lease: lease, requestKey: key, amounts: amounts)
        } catch UltronError.limitExceeded(let reason) {
            throw reason == "circuit_open" ? MeterError.circuitOpen : MeterError.refused(reason: reason)
        }
        nextKey += 1
        let ledgerTicket = Self.ledgerTicket(meter: id, key: key)
        do {
            try ledger.append(Ledger.Entry(t: clock(), kind: "hold", micros: worst, model: model, ticket: ledgerTicket))
        } catch {
            try throttle.release(lease: lease, reservation: reservation)
            throw MeterError.ledgerUnwritable
        }
        open[key] = OpenCall(reservation: reservation, ledgerTicket: ledgerTicket, amounts: amounts, price: price,
                             model: model, worstCaseMicros: worst)
        return MeterTicket(id: key, meter: id, model: model, worstCaseMicros: worst)
    }

    /// Charges a finished call and records it in the ledger. With `usage`
    /// nil (the provider reported none, or the call failed after it was
    /// sent) the worst case is charged. Returns true if the circuit breaker
    /// is now open. At most once per ticket, and only on the meter that
    /// issued it (otherwise `.unknownTicket`, and nothing changes).
    ///
    /// The spend line (which settles the ticket's hold) is written (and
    /// synced) before the throttle is charged. If it cannot be written the
    /// call is still charged (the money is spent) and `finish` returns
    /// normally; the line is held in memory and `begin` throws
    /// `.ledgerUnwritable` until it has been written. Until then a restart
    /// charges the hold's worst case.
    @discardableResult
    public func finish(_ ticket: MeterTicket, usage: TokenUsage?) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard ticket.meter == id, let call = open.removeValue(forKey: ticket.id) else { throw MeterError.unknownTicket }
        // Usage comes from the network: a cost too large to represent is
        // charged as the maximum, which opens the breaker.
        let actual = usage.map { Self.cost($0, call.price) ?? .max } ?? call.worstCaseMicros
        unwritten.append(Ledger.Entry(t: clock(), kind: "spend", micros: actual, model: call.model, ticket: call.ledgerTicket))
        try? writeUnwritten()
        let breakerOpen = try throttle.settle(lease: lease, reservation: call.reservation, actualSpendMicros: actual)
        if breakerOpen && !tripped { trip() }
        return breakerOpen
    }

    /// Releases a call that never left the device, without charging it, and
    /// writes a release line settling its hold. A release line that cannot
    /// be written is held like a spend line (`begin` throws
    /// `.ledgerUnwritable` until it is written; a restart meanwhile charges
    /// the hold's worst case).
    public func abandon(_ ticket: MeterTicket) throws {
        lock.lock(); defer { lock.unlock() }
        guard ticket.meter == id, let call = open.removeValue(forKey: ticket.id) else { throw MeterError.unknownTicket }
        unwritten.append(Ledger.Entry(t: clock(), kind: "release", micros: 0, model: call.model, ticket: call.ledgerTicket))
        try? writeUnwritten()
        try throttle.release(lease: lease, reservation: call.reservation)
    }

    public func status() throws -> MeterStatus {
        lock.lock(); defer { lock.unlock() }
        let u = try throttle.usage()
        let (spend, overflow) = u.windowSpendMicros.addingReportingOverflow(carriedOverCap ?? 0)
        return MeterStatus(windowSpendMicros: overflow ? .max : spend, reservedMicros: u.reservedSpendMicros,
                           capMicros: settings.capMicros, circuitOpen: tripped || u.circuitOpen)
    }

    /// True while a ledger line is held only in memory because it could not
    /// be written (see `.ledgerUnwritable`). A restart meanwhile loses it.
    public var hasUnwrittenLines: Bool {
        lock.lock(); defer { lock.unlock() }
        return !unwritten.isEmpty
    }

    /// Owner action: closes the circuit breaker (Face ID through `owner`)
    /// and starts a new spending period, as a restart after the reset would:
    /// a reset marker is written and the window spend is zero. The owner
    /// check runs without the meter's lock, so other meter calls answer
    /// meanwhile. Calls in flight at the reset are charged to the new
    /// period when they finish (their reservations move to it, and their
    /// holds are written again after the reset marker, so a restart before
    /// they finish charges them to the new period).
    public func resetCircuit(owner: SeedProvider, reason: String = "Resume cloud model calls after reaching the spending limit") throws {
        lock.lock(); let current = throttle; lock.unlock()
        try current.resetCircuit(owner: owner, reason: reason)

        lock.lock(); defer { lock.unlock() }
        let (fresh, freshLease) = try Self.makeThrottle(settings)
        var moved = open
        for (key, call) in open {
            // These all fit at once in the old throttle, so they fit in an empty one.
            moved[key]?.reservation = try fresh.reserve(lease: freshLease, requestKey: key, amounts: call.amounts)
        }
        // Earlier spend belongs before the marker.
        try writeUnwritten()
        let now = clock()
        try ledger.append(Ledger.Entry(t: now, kind: "reset", micros: 0, model: ""))
        for key in open.keys.sorted() {
            guard let call = open[key] else { continue }
            do {
                try ledger.append(Ledger.Entry(t: now, kind: "hold", micros: call.worstCaseMicros, model: call.model,
                                               ticket: call.ledgerTicket))
            } catch { throw MeterError.ledgerUnwritable }
        }
        throttle = fresh
        lease = freshLease
        open = moved
        carriedOverCap = nil
        tripped = false
    }

    /// Owner action, for a ledger the meter refuses to open
    /// (`.corruptLedger`): after Face ID through `owner`, renames the damaged
    /// file to `<name>.damaged-<unix seconds>` (kept, mode 0600, never
    /// deleted) and starts a fresh ledger holding one reset marker. Returns
    /// the kept file's URL. If the owner check fails, nothing changes.
    public static func recoverDamagedLedger(at url: URL, owner: SeedProvider, reason: String,
                                            clock: @escaping MeterClock = { UInt64(Date().timeIntervalSince1970) }) throws -> URL {
        try owner.withSeed(reason: reason) { _ in
            let kept = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).damaged-\(clock())")
            do {
                try FileManager.default.moveItem(at: url, to: kept)
            } catch {
                throw MeterError.ledger("cannot set the damaged ledger aside: \(error.localizedDescription)")
            }
            guard chmod(kept.path, 0o600) == 0 else {
                throw MeterError.ledger("cannot set the damaged ledger's permissions (errno \(errno))")
            }
            try Ledger(url: url).append(Ledger.Entry(t: clock(), kind: "reset", micros: 0, model: ""))
            return kept
        }
    }

    /// The ledger id of ticket `key` from meter `meter`: unique across launches.
    static func ledgerTicket(meter: MeterID, key: UInt64) -> String {
        String(format: "%016llx%016llx-%llu", meter.high, meter.low, key)
    }

    /// Opens the breaker and records it in the ledger with a trip line (held
    /// in memory if it cannot be written yet). Caller holds `lock`.
    private func trip() {
        tripped = true
        unwritten.append(Ledger.Entry(t: clock(), kind: "trip", micros: 0, model: ""))
        try? writeUnwritten()
    }

    /// Writes the held lines, oldest first. Caller holds `lock`.
    private func writeUnwritten() throws {
        while let entry = unwritten.first {
            do { try ledger.append(entry) } catch { throw MeterError.ledgerUnwritable }
            unwritten.removeFirst()
        }
    }

    /// ceil(input × inputPrice / 1e6) + ceil(output × outputPrice / 1e6), or nil on overflow.
    static func cost(_ usage: TokenUsage, _ price: ModelPrice) -> UInt64? {
        guard let a = ceilPerMillion(usage.input, price.inputMicrosPerMillion),
              let b = ceilPerMillion(usage.output, price.outputMicrosPerMillion) else { return nil }
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? nil : sum
    }

    private static func ceilPerMillion(_ tokens: UInt64, _ price: UInt64) -> UInt64? {
        let million: UInt64 = 1_000_000
        let product = tokens.multipliedFullWidth(by: price)
        guard product.high < million else { return nil }
        let (q, r) = million.dividingFullWidth(product)
        if r == 0 { return q }
        return q == .max ? nil : q + 1
    }
}

/// The append-only spend ledger (JSON Lines).
struct Ledger {
    struct Entry: Codable {
        let t: UInt64
        let kind: String
        let micros: UInt64
        let model: String
        /// The call's ticket id: on every hold and release line, and on spend
        /// lines written since holds were added. Never on reset or trip lines.
        var ticket: String? = nil
    }

    static let keys: Set<String> = ["t", "kind", "micros", "model"]
    static let ticketKeys = keys.union(["ticket"])

    /// The keys a line of `kind` may have, or nil for an unknown kind.
    private static func allowedKeys(_ kind: String) -> [Set<String>]? {
        switch kind {
        case "reset", "trip": [keys]
        case "spend": [keys, ticketKeys]
        case "hold", "release": [ticketKeys]
        default: nil
        }
    }

    /// 32 lowercase hex digits, a dash, then a decimal number (`ModelMeter.ledgerTicket`).
    static func isTicketID(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 32, (1...20).contains(parts[1].count) else { return false }
        return parts[0].allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase }
            && parts[1].allSatisfy { $0.isASCII && $0.isNumber }
    }
    let url: URL

    /// Opens the ledger, creating it (mode 0600) and its directory if needed.
    init(url: URL) throws {
        self.url = url
        var folder: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        folder[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: folder)
        } catch {
            throw MeterError.ledger("cannot create the ledger folder: \(error.localizedDescription)")
        }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw MeterError.ledger("cannot open the ledger (errno \(errno))") }
        defer { close(fd) }
        guard fchmod(fd, 0o600) == 0 else { throw MeterError.ledger("cannot set ledger permissions (errno \(errno))") }
        #if os(iOS)
        // Readable from the first unlock after boot until shutdown, so a call
        // that finishes after the phone locks is still recorded.
        do {
            for path in [url.deletingLastPathComponent().path, url.path] {
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                      ofItemAtPath: path)
            }
        } catch {
            throw MeterError.ledger("cannot protect the ledger: \(error.localizedDescription)")
        }
        #endif
    }

    func entries() throws -> [Entry] {
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw MeterError.ledger("cannot read the ledger: \(error.localizedDescription)")
        }
        var lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return try lines.enumerated().map { i, line in
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let entry = try? JSONDecoder().decode(Entry.self, from: Data(line)),
                  let allowed = Self.allowedKeys(entry.kind), allowed.contains(Set(object.keys)),
                  object["ticket"] == nil || entry.ticket.map(Self.isTicketID) == true else {
                throw MeterError.corruptLedger(line: i + 1)
            }
            return entry
        }
    }

    /// Spend after the last reset marker that is still inside the window
    /// (an entry at time t counts while now - t < window, as in the throttle;
    /// entries dated in the future count), plus the worst case of each hold
    /// there whose ticket has no spend or release line after the marker,
    /// dated by the hold. Saturates at UInt64.max. `tripped` is whether a
    /// trip line follows the last reset marker, however old it is.
    func load(now: UInt64, windowSecs: UInt64) throws -> (spend: UInt64, tripped: Bool) {
        let all = try entries()
        let start = (all.lastIndex { $0.kind == "reset" }).map { $0 + 1 } ?? 0
        let period = all[start...]
        let settled = Set(period.compactMap { $0.kind == "spend" || $0.kind == "release" ? $0.ticket : nil })
        func charged(_ e: Entry) -> Bool {
            switch e.kind {
            case "spend": true
            case "hold": !settled.contains(e.ticket ?? "")
            default: false
            }
        }
        var sum: UInt64 = 0
        for e in period where charged(e) && (e.t > now ? 0 : now - e.t) < windowSecs {
            let (s, overflow) = sum.addingReportingOverflow(e.micros)
            sum = overflow ? .max : s
        }
        return (sum, period.contains { $0.kind == "trip" })
    }

    /// Appends one line and syncs it to disk.
    func append(_ entry: Entry) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(entry)
        line.append(UInt8(ascii: "\n"))
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CLOEXEC)
        guard fd >= 0 else { throw MeterError.ledger("cannot open the ledger (errno \(errno))") }
        defer { close(fd) }
        let written = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard written == line.count, fsync(fd) == 0 else { throw MeterError.ledger("cannot write the ledger (errno \(errno))") }
    }
}
