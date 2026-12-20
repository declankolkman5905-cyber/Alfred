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
    /// `thoughtsTokenCount` (thinking, billed as output) is added when present.
    public static func gemini(_ response: [String: Any]) -> TokenUsage? {
        guard let u = response["usageMetadata"] as? [String: Any],
              let input = count(u["promptTokenCount"]), let output = count(u["candidatesTokenCount"]) else { return nil }
        let thoughts = count(u["thoughtsTokenCount"]) ?? 0
        let (total, overflow) = output.addingReportingOverflow(thoughts)
        return TokenUsage(input: input, output: overflow ? .max : total)
    }

    /// OpenAI-compatible: `usage.prompt_tokens` and `completion_tokens`.
    public static func openAI(_ response: [String: Any]) -> TokenUsage? {
        pair(response, "prompt_tokens", "completion_tokens")
    }

    /// Anthropic: `usage.input_tokens` and `output_tokens`.
    public static func anthropic(_ response: [String: Any]) -> TokenUsage? {
        pair(response, "input_tokens", "output_tokens")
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

    /// A non-negative whole number; never a boolean.
    private static func count(_ value: Any?) -> UInt64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n as? UInt64
    }
}

/// Permission for one model call, from `ModelMeter.begin`.
public struct MeterTicket: Sendable, Hashable {
    let id: UInt64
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
/// overspend opens a circuit breaker that only the owner can reset.
///
/// At launch the meter sums the ledger's spend entries after the last reset
/// marker and inside the window. If the sum is at or above the cap, every
/// call is refused until the owner resets. Otherwise the sum is charged to
/// the throttle as one spend made now: it then ages out a full window from
/// launch, not from when it was really spent, which is conservative. The
/// throttle ages spend by the system clock; `clock` dates ledger entries
/// and decides which count at launch.
///
/// The ledger is JSON Lines, one `{"t", "kind", "micros", "model"}` object
/// per line; it holds nothing else (no prompts, replies or keys). Entries
/// are never deleted. Use one meter per ledger file.
public final class ModelMeter: @unchecked Sendable {
    public let settings: MeterSettings
    public let prices: PriceTable
    private let throttle: UltronThrottle
    private let lease: UInt64
    private let ledger: Ledger
    private let clock: MeterClock
    private let lock = NSLock()
    private var nextKey: UInt64 = 1
    private var open: [UInt64: (reservation: UInt64, price: ModelPrice)] = [:]
    /// Ledger spend at launch that reached the cap; refuses calls until reset.
    private var carriedOverCap: UInt64?

    public init(settings: MeterSettings, prices: PriceTable, ledgerURL: URL,
                clock: @escaping MeterClock = { UInt64(Date().timeIntervalSince1970) }) throws {
        try settings.validate()
        self.settings = settings
        self.prices = prices
        self.clock = clock
        guard let context = settings.contextTokens else { throw MeterError.invalidSettings("token limits too large") }
        throttle = try UltronThrottle(limits: ThrottleLimits(
            maxContextTokens: context, maxAgentSlots: settings.maxConcurrentCalls,
            maxSpendMicros: settings.capMicros, spendWindowSecs: settings.windowSecs))
        lease = try throttle.registerAgent("jarvis-cloud-models")
        ledger = try Ledger(url: ledgerURL)

        let carried = try ledger.windowSpend(now: clock(), windowSecs: settings.windowSecs)
        if carried >= settings.capMicros {
            carriedOverCap = carried
        } else if carried > 0 {
            let r = try throttle.reserve(lease: lease, requestKey: 0, amounts: ResourceAmounts(spendMicros: carried))
            try throttle.settle(lease: lease, reservation: r, actualSpendMicros: carried)
        }
    }

    /// Reserves the worst case for one call. Throws `MeterError` and
    /// reserves nothing if the call may not go ahead.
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
        // The throttle checks its breaker only for calls that cost something;
        // the meter refuses every call while it is open.
        let breakerOpen = try throttle.usage().circuitOpen
        if carriedOverCap != nil || breakerOpen { throw MeterError.circuitOpen }
        let key = nextKey
        let reservation: UInt64
        do {
            reservation = try throttle.reserve(lease: lease, requestKey: key, amounts: ResourceAmounts(
                contextTokens: inputTokens + maxOutputTokens, agentSlots: 1, spendMicros: worst))
        } catch UltronError.limitExceeded(let reason) {
            throw reason == "circuit_open" ? MeterError.circuitOpen : MeterError.refused(reason: reason)
        }
        nextKey += 1
        open[key] = (reservation, price)
        return MeterTicket(id: key, model: model, worstCaseMicros: worst)
    }

    /// Charges a finished call and records it in the ledger. With `usage`
    /// nil (the provider reported none, or the call failed after it was
    /// sent) the worst case is charged. Returns true if the circuit breaker
    /// is now open. At most once per ticket.
    @discardableResult
    public func finish(_ ticket: MeterTicket, usage: TokenUsage?) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let entry = open.removeValue(forKey: ticket.id) else { throw MeterError.unknownTicket }
        // Usage comes from the network: a cost too large to represent is
        // charged as the maximum, which opens the breaker.
        let actual = usage.map { Self.cost($0, entry.price) ?? .max } ?? ticket.worstCaseMicros
        let opened = try throttle.settle(lease: lease, reservation: entry.reservation, actualSpendMicros: actual)
        try ledger.append(kind: "spend", micros: actual, model: ticket.model, t: clock())
        return opened
    }

    /// Releases a call that never left the device, without charging it.
    public func abandon(_ ticket: MeterTicket) throws {
        lock.lock(); defer { lock.unlock() }
        guard let entry = open.removeValue(forKey: ticket.id) else { throw MeterError.unknownTicket }
        try throttle.release(lease: lease, reservation: entry.reservation)
    }

    public func status() throws -> MeterStatus {
        lock.lock(); defer { lock.unlock() }
        let u = try throttle.usage()
        let (spend, overflow) = u.windowSpendMicros.addingReportingOverflow(carriedOverCap ?? 0)
        return MeterStatus(windowSpendMicros: overflow ? .max : spend, reservedMicros: u.reservedSpendMicros,
                           capMicros: settings.capMicros, circuitOpen: carriedOverCap != nil || u.circuitOpen)
    }

    /// Owner action: closes the circuit breaker (Face ID through `owner`),
    /// then writes a reset marker; spend before it no longer counts at the
    /// next launch. Other meter calls wait while the owner authenticates.
    public func resetCircuit(owner: SeedProvider, reason: String = "Resume cloud model calls after reaching the spending limit") throws {
        lock.lock(); defer { lock.unlock() }
        try throttle.resetCircuit(owner: owner, reason: reason)
        carriedOverCap = nil
        try ledger.append(kind: "reset", micros: 0, model: "", t: clock())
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
    }

    static let keys: Set<String> = ["t", "kind", "micros", "model"]
    let url: URL

    /// Opens the ledger, creating it (mode 0600) and its directory if needed.
    init(url: URL) throws {
        self.url = url
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw MeterError.ledger("cannot create the ledger folder: \(error.localizedDescription)")
        }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw MeterError.ledger("cannot open the ledger (errno \(errno))") }
        defer { close(fd) }
        guard fchmod(fd, 0o600) == 0 else { throw MeterError.ledger("cannot set ledger permissions (errno \(errno))") }
        #if os(iOS)
        do {
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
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
                  Set(object.keys) == Self.keys,
                  let entry = try? JSONDecoder().decode(Entry.self, from: Data(line)),
                  entry.kind == "spend" || entry.kind == "reset" else {
                throw MeterError.corruptLedger(line: i + 1)
            }
            return entry
        }
    }

    /// Spend after the last reset marker that is still inside the window
    /// (an entry at time t counts while now - t < window, as in the throttle;
    /// entries dated in the future count). Saturates at UInt64.max.
    func windowSpend(now: UInt64, windowSecs: UInt64) throws -> UInt64 {
        let all = try entries()
        let start = (all.lastIndex { $0.kind == "reset" }).map { $0 + 1 } ?? 0
        var sum: UInt64 = 0
        for e in all[start...] where e.kind == "spend" && (e.t > now ? 0 : now - e.t) < windowSecs {
            let (s, overflow) = sum.addingReportingOverflow(e.micros)
            sum = overflow ? .max : s
        }
        return sum
    }

    func append(kind: String, micros: UInt64, model: String, t: UInt64) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(Entry(t: t, kind: kind, micros: micros, model: model))
        line.append(UInt8(ascii: "\n"))
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CLOEXEC)
        guard fd >= 0 else { throw MeterError.ledger("cannot open the ledger (errno \(errno))") }
        defer { close(fd) }
        let written = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard written == line.count, fsync(fd) == 0 else { throw MeterError.ledger("cannot write the ledger (errno \(errno))") }
    }
}
