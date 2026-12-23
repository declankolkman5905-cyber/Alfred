import Foundation
import UltronKit

/// Permission for one cloud call. It always finishes on the meter that issued it.
struct SpendTicket {
    fileprivate let meter: ModelMeter
    fileprivate let ticket: MeterTicket
    /// The output cap to put in the request: the meter reserved for exactly this many tokens.
    let maxOutputTokens: UInt64
}

/// What Settings, Spending shows.
struct SpendSnapshot {
    var prices: [String: ModelPrice] = [:]
    var settings: MeterSettings?
    var status: MeterStatus?
    /// Why cloud calls are refused right now, in plain words; nil when they are not.
    var problem: String?
}

/// The spend meter in front of every cloud model call and every cloud voice request.
///
/// The owner enters every price, the cap and the window (Settings, Spending); there are
/// no default prices or limits, only technical defaults. A call whose model has no
/// owner-entered price is refused. Files live in Application Support/ultron/ and hold
/// numbers and model names only: never prompts, replies, keys or images.
///
/// Thread-safe: providers call `begin`/`finish` from background tasks.
final class Spending: @unchecked Sendable {
    static let shared = Spending()
    /// Posted after the owner saved prices or limits, or reset spending.
    static let changed = Notification.Name("jarvis.spending.changed")

    // Technical limits. The owner can change Longest reply; prices, cap and window have no defaults.
    static let defaultMaxConcurrentCalls: UInt64 = 4
    static let defaultMaxInputTokens: UInt64 = 500_000
    static let defaultMaxOutputTokens: UInt64 = 8_192
    /// The phrase the owner types before Face ID to reset spending.
    static let resetPhrase = "reset spend"

    static let noPriceSentence = SpendRules.noPriceSentence

    /// Price-table key for a model of the AI brain.
    static func modelKey(_ p: Provider, _ model: String) -> String { "\(p.rawValue):\(model)" }
    /// Price-table key for a cloud voice; its price is per million characters.
    static func voiceKey(_ p: CloudProvider, _ model: String) -> String { "voice:\(p.rawValue):\(model)" }

    /// Input tokens for a request body: an upper bound (see SpendEstimate), with images counted by
    /// the formula of the provider that receives them.
    static func inputTokens(_ body: [String: Any], provider: Provider) throws -> UInt64 {
        let rule: SpendEstimate.ImageRule
        switch provider {
        case .anthropic: rule = .anthropic
        case .gemini: rule = .gemini
        case .openai: rule = .openai
        case .openrouter, .groq, .custom: rule = .largest
        }
        return try SpendEstimate.inputTokens(body, rule: rule)
    }

    private let lock = NSLock()
    private var prices = PriceTable()
    private var settings: MeterSettings?
    private var meter: ModelMeter?
    /// Why calls are refused (missing limits, unreadable or damaged files); nil when the meter is ready.
    private var problem: String?
    /// The meter must be rebuilt from the files before the next call.
    private var stale = true
    /// Tickets not yet finished or abandoned. The meter is rebuilt only when this is zero,
    /// so every open ticket belongs to the current meter.
    private var inFlight = 0

    private let directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ultron", isDirectory: true)
    private var ledgerURL: URL { directory.appendingPathComponent("spend-ledger.jsonl") }
    private var pricesURL: URL { directory.appendingPathComponent("prices.json") }
    private var settingsURL: URL { directory.appendingPathComponent("meter-settings.json") }

    // MARK: calls

    /// Reserves the worst case for one model call; the request must cap its reply at
    /// `maxOutputTokens` of the returned ticket. Throws a JarvisError Jarvis can say.
    /// `outputCap` lowers the owner's Longest reply for providers with a smaller original limit.
    func begin(model: String, inputTokens: UInt64, outputCap: UInt64? = nil) throws -> SpendTicket {
        try start(model: model, inputTokens: inputTokens, outputTokens: nil, outputCap: outputCap)
    }

    /// Reserves one cloud voice request, metered by characters with no output.
    func beginVoice(model: String, characters: UInt64) throws -> SpendTicket {
        // Zero is the smallest output the meter allows.
        try start(model: model, inputTokens: characters, outputTokens: 0)
    }

    /// Charges a call that was sent. `usage` nil charges the worst case. A spend line the meter
    /// can't write is held in it (`hasUnwrittenLines`) and its `begin` refuses until it's written.
    func finish(_ t: SpendTicket, usage: TokenUsage?) {
        // Throws only for a ticket this meter didn't issue, which a SpendTicket can't be.
        let settled = (try? t.meter.finish(t.ticket, usage: usage)) != nil
        lock.lock(); defer { lock.unlock() }
        inFlight -= 1
        // The one place a ticket settles, so each paid call reaches the action log exactly once.
        if settled { logCost(t, usage: usage) }
    }

    /// Dollars for one settled call: what the provider's usage costs at the owner's prices, or the
    /// reserved worst case when no usage came back (as the meter charges it). Caller holds `lock`.
    private func logCost(_ t: SpendTicket, usage: TokenUsage?) {
        let model = t.ticket.model
        let micros: Double
        if let usage, let price = prices.price(for: model) {
            micros = (Double(usage.input) * Double(price.inputMicrosPerMillion)
                      + Double(usage.output) * Double(price.outputMicrosPerMillion)) / 1_000_000
        } else {
            micros = Double(t.ticket.worstCaseMicros)
        }
        guard micros > 0 else { return }
        ActionLogStore.shared.record(tool: model.hasPrefix("voice:") ? "cloud_voice" : "model_call",
                                     outcome: .done, code: "paid_call", cost: micros / 1_000_000)
    }

    /// Releases a call that never left the phone. An unwritten release line is held like a spend line.
    func abandon(_ t: SpendTicket) {
        try? t.meter.abandon(t.ticket)
        lock.lock(); defer { lock.unlock() }
        inFlight -= 1
    }

    private func start(model: String, inputTokens: UInt64, outputTokens: UInt64?, outputCap: UInt64? = nil) throws -> SpendTicket {
        lock.lock(); defer { lock.unlock() }
        if stale {
            guard inFlight == 0 else {
                throw JarvisError(message: "I'm applying new spending settings. Ask me again in a moment.")
            }
            // A rebuild would drop lines the old meter holds unwritten. It stays in use, writing
            // them before its next call (or refusing with .ledgerUnwritable), until they're written.
            if meter?.hasUnwrittenLines != true { rebuildLocked() }
        }
        // Every AI call and every cloud voice passes here, so nothing that charges gets past the owner's switch.
        if Settings.freeOnlyNow, let r = SpendRules.paidRefusal(model, prices.price(for: model)) {
            throw JarvisError(message: r.message, next: r.tryNextModel, out: true)
        }
        if let problem { throw JarvisError(message: problem, out: true) }
        guard let meter else { throw JarvisError(message: "I need a spending cap and window first: Settings, Spending.", out: true) }
        let output = outputTokens ?? SpendEstimate.outputTokens(longestReply: meter.settings.maxOutputTokens, cap: outputCap)
        do {
            let ticket = try meter.begin(model: model, inputTokens: inputTokens, maxOutputTokens: output)
            inFlight += 1
            return SpendTicket(meter: meter, ticket: ticket, maxOutputTokens: output)
        } catch let e as MeterError {
            throw Self.refusal(e)
        }
    }

    private static func refusal(_ e: MeterError) -> JarvisError {
        let r = SpendRules.refusal(e)
        return JarvisError(message: r.message, next: r.tryNextModel, out: true, overLimit: r.overLimit)
    }

    /// Whether the price list and the owner's switch would let a call to this model go out. Reserves nothing.
    func mayCall(_ model: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if stale && inFlight == 0 && meter?.hasUnwrittenLines != true { rebuildLocked() }
        guard let price = prices.price(for: model) else { return false }
        return !Settings.freeOnlyNow || SpendRules.paidRefusal(model, price) == nil
    }

    // MARK: files

    /// Reads the files and builds a new meter. Leaves `stale` set if something may
    /// succeed on a later try (for example a file locked while the phone is locked).
    private func rebuildLocked() {
        meter = nil
        problem = nil
        do {
            try makeDirectory()
        } catch {
            problem = "I can't open my spending files, so I won't make cloud calls right now."
            return
        }
        do {
            prices = try read(PriceTable.self, from: pricesURL) ?? PriceTable()
        } catch FileProblem.unreadable {
            problem = "I can't read my price list right now, so I won't make cloud calls."
            return
        } catch {
            prices = PriceTable()
            problem = "My price list file is damaged, so I won't make cloud calls. Enter the prices again in Settings, Spending."
            stale = false
            return
        }
        do {
            settings = try read(MeterSettings.self, from: settingsURL)
        } catch FileProblem.unreadable {
            problem = "I can't read my spending limits right now, so I won't make cloud calls."
            return
        } catch {
            settings = nil
            problem = "My spending limits file is damaged, so I won't make cloud calls. Enter the cap and window again in Settings, Spending."
            stale = false
            return
        }
        guard let settings else { stale = false; return }
        do {
            meter = try ModelMeter(settings: settings, prices: prices, ledgerURL: ledgerURL)
            stale = false
        } catch MeterError.corruptLedger {
            // Repair comes with the meter's recovery tool; until then nothing is sent.
            problem = "My spending record is damaged, so I won't make cloud calls until it's repaired."
            stale = false
        } catch {
            problem = "I can't open my spending record, so I won't make cloud calls right now."
        }
    }

    private enum FileProblem: Error { case unreadable, damaged }

    /// nil when the file does not exist yet.
    private func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw FileProblem.unreadable }
        #if os(iOS)
        // Files of older versions, see `write`.
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw FileProblem.damaged }
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try makeDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        #if os(iOS)
        // Prices and limits only, nothing private. Alfred is asked on a locked iPhone too, and the first question
        // after a start reads these: with complete protection he would refuse it.
        try encoder.encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try encoder.encode(value).write(to: url, options: [.atomic])
        #endif
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func makeDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    // MARK: owner settings

    /// The current prices, limits and status. Reads files, so call it off the main thread.
    func snapshot() -> SpendSnapshot {
        lock.lock()
        if stale && inFlight == 0 && meter?.hasUnwrittenLines != true { rebuildLocked() }
        var s = SpendSnapshot(prices: prices.prices, settings: settings, status: nil, problem: problem)
        let m = meter
        lock.unlock()
        s.status = try? m?.status()
        if s.problem == nil, m?.hasUnwrittenLines == true { s.problem = SpendRules.ledgerUnwritableSentence }
        return s
    }

    /// Sets (or, with nil, removes) the owner's price for one key and saves the price list.
    /// Returns false when the price is unchanged; throws a JarvisError saying why a save is refused.
    @discardableResult
    func setPrice(_ key: String, _ price: ModelPrice?) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        var all = prices.prices
        all[key] = price
        let table = try PriceTable(all)
        guard try mayReplaceLocked(table, over: prices) else { return false }
        try write(table, to: pricesURL)
        prices = table
        stale = true
        return true
    }

    /// Saves the owner's cap, window and Longest reply. Returns false when they are unchanged;
    /// throws a JarvisError saying why a save is refused.
    @discardableResult
    func setLimits(_ s: MeterSettings) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        try s.validate()
        guard try mayReplaceLocked(s, over: settings) else { return false }
        try write(s, to: settingsURL)
        settings = s
        stale = true
        return true
    }

    /// Whether a save may go ahead (and mark the meter for a rebuild): false when nothing changed;
    /// throws while the breaker is open or the meter holds unwritten lines. Without a meter there is
    /// nothing to lose: a rebuild reads the breaker back from the ledger's trip lines.
    private func mayReplaceLocked<T: Equatable>(_ new: T, over current: T) throws -> Bool {
        var circuitOpen = false, unwritten = false
        if let meter {
            unwritten = meter.hasUnwrittenLines
            // A status that can't be read counts as open: a save then can't close the breaker.
            circuitOpen = (try? meter.status())?.circuitOpen ?? true
        }
        switch SpendRules.save(new, over: current, circuitOpen: circuitOpen, unwrittenLines: unwritten) {
        case .save: return true
        case .unchanged: return false
        case .refuse(let why): throw JarvisError(message: why)
        }
    }

    /// Owner only: the exact phrase, then Face ID through the owner key. Blocks while Face ID
    /// shows, so never call it on the main thread.
    func resetSpending(phrase: String) throws {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard phrase == Self.resetPhrase else {
            throw JarvisError(message: "Type \(Self.resetPhrase) exactly to reset spending.")
        }
        lock.lock()
        let m = meter, why = problem
        lock.unlock()
        guard let m else {
            throw JarvisError(message: why ?? "There is no spending to reset yet: enter the cap and window first.")
        }
        do {
            try m.resetCircuit(owner: KeychainSeedProvider(service: "com.myjarvis.app.ultron-owner", account: "owner-seed"))
        } catch {
            throw JarvisError(message: SpendRules.resetFailure(error))
        }
    }
}
