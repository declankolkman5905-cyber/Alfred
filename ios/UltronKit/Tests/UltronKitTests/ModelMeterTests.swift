import Foundation
import Testing
@testable import UltronKit

/// A clock the test moves by hand (unix seconds).
final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: UInt64
    init(_ t: UInt64) { self.t = t }
    var seconds: UInt64 { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: UInt64) { lock.lock(); t += s; lock.unlock() }
    var meterClock: MeterClock { { [self] in seconds } }
}

/// A temporary folder holding the ledger in a subfolder the meter must create.
struct LedgerDir {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ultronkit-meter-\(UUID().uuidString)")
    var url: URL { root.appendingPathComponent("meter/ledger.jsonl") }

    func write(_ lines: [String]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: url)
    }

    func lines() throws -> [[String: Any]] {
        try String(decoding: Data(contentsOf: url), as: UTF8.self).split(separator: "\n").map {
            try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

let meterStart: UInt64 = 1_800_000_000
/// One micro-dollar per input token, two per output token.
let meterPrices = try! PriceTable(["m": ModelPrice(inputMicrosPerMillion: 1_000_000, outputMicrosPerMillion: 2_000_000)])

func meterSettings(cap: UInt64 = 1_000_000) throws -> MeterSettings {
    try MeterSettings(capMicros: cap, windowSecs: 3_600, maxConcurrentCalls: 2,
                      maxInputTokens: 1_000_000, maxOutputTokens: 10_000)
}

func spend(_ t: UInt64, _ micros: UInt64) -> String {
    #"{"kind":"spend","micros":\#(micros),"model":"m","t":\#(t)}"#
}

func resetLine(_ t: UInt64) -> String { #"{"kind":"reset","micros":0,"model":"","t":\#(t)}"# }

func makeMeter(_ dir: LedgerDir, _ clock: FakeClock, cap: UInt64 = 1_000_000,
               prices: PriceTable = meterPrices) throws -> ModelMeter {
    try ModelMeter(settings: try meterSettings(cap: cap), prices: prices, ledgerURL: dir.url, clock: clock.meterClock)
}

@Test func anOverspendOpensTheCircuitUntilTheOwnerResets() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    let meter = try makeMeter(dir, clock)
    let ticket = try meter.begin(model: "m", inputTokens: 100, maxOutputTokens: 100)
    #expect(ticket.worstCaseMicros == 300)
    // The reply used far more output than reserved: 100 + 2 × 5,000.
    #expect(try meter.finish(ticket, usage: TokenUsage(input: 100, output: 5_000)))
    #expect(throws: MeterError.circuitOpen) { try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1) }
    #expect(try meter.status() == MeterStatus(windowSpendMicros: 10_100, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: true))
    #expect(throws: UltronError.denied(reason: "owner_not_authenticated")) { try meter.resetCircuit(owner: NoOwner()) }
    #expect(throws: MeterError.circuitOpen) { try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1) }
    try meter.resetCircuit(owner: InMemorySeeds(seed: try Ultron.generateSeed()))
    #expect(try !meter.status().circuitOpen)
    try meter.abandon(try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1))
    #expect(try dir.lines().map { $0["kind"] as? String } == ["spend", "reset"])
}

@Test func aRestartWithTheLedgerAtOrOverTheCapRefusesUntilReset() throws {
    for spent: UInt64 in [1_000_000, 1_500_000] {
        let dir = LedgerDir(); defer { dir.remove() }
        let clock = FakeClock(meterStart)
        try dir.write([spend(meterStart - 600, spent / 2), spend(meterStart - 10, spent - spent / 2)])
        let meter = try makeMeter(dir, clock)
        #expect(try meter.status() == MeterStatus(windowSpendMicros: spent, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: true))
        #expect(throws: MeterError.circuitOpen) { try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 0) }
        // Even a free model is refused while the circuit is open.
        let free = try PriceTable(["local": ModelPrice(inputMicrosPerMillion: 0, outputMicrosPerMillion: 0)])
        let freeMeter = try makeMeter(dir, clock, prices: free)
        #expect(throws: MeterError.circuitOpen) { try freeMeter.begin(model: "local", inputTokens: 1, maxOutputTokens: 1) }

        #expect(throws: UltronError.denied(reason: "owner_not_authenticated")) { try meter.resetCircuit(owner: NoOwner()) }
        try meter.resetCircuit(owner: InMemorySeeds(seed: try Ultron.generateSeed()))
        #expect(try meter.status() == MeterStatus(windowSpendMicros: 0, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: false))
        try meter.abandon(try meter.begin(model: "m", inputTokens: 1_000_000, maxOutputTokens: 0))
    }
}

@Test func aRestartUnderTheCapLeavesOnlyTheRemainingHeadroom() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    try dir.write([spend(meterStart - 1_000, 100_000), spend(meterStart - 5, 200_000)])
    let meter = try makeMeter(dir, clock)
    #expect(try meter.status() == MeterStatus(windowSpendMicros: 300_000, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: false))
    #expect(throws: MeterError.refused(reason: "spend_exhausted")) {
        try meter.begin(model: "m", inputTokens: 700_001, maxOutputTokens: 0)
    }
    let ticket = try meter.begin(model: "m", inputTokens: 700_000, maxOutputTokens: 0)
    #expect(try meter.status().reservedMicros == 700_000)
    try meter.abandon(ticket)
}

@Test func aResetMarkerClearsEarlierSpend() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    try dir.write([spend(meterStart - 100, 2_000_000), resetLine(meterStart - 50), spend(meterStart - 20, 100_000)])
    let meter = try makeMeter(dir, FakeClock(meterStart))
    #expect(try meter.status() == MeterStatus(windowSpendMicros: 100_000, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: false))
}

@Test func entriesOlderThanTheWindowAreIgnored() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    // An entry counts while now - t < window (3,600 s); one dated in the future counts.
    try dir.write([spend(meterStart - 3_600, 900_000), spend(meterStart - 3_599, 50_000), spend(meterStart + 30, 7)])
    let meter = try makeMeter(dir, FakeClock(meterStart))
    #expect(try meter.status().windowSpendMicros == 50_007)
}

@Test func unpricedModelsAndOversizedCallsAreRefused() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let meter = try makeMeter(dir, FakeClock(meterStart))
    #expect(throws: MeterError.noPrice(model: "gpt-unknown")) {
        try meter.begin(model: "gpt-unknown", inputTokens: 1, maxOutputTokens: 1)
    }
    #expect(throws: MeterError.inputTooLarge(tokens: 1_000_001, max: 1_000_000)) {
        try meter.begin(model: "m", inputTokens: 1_000_001, maxOutputTokens: 1)
    }
    #expect(throws: MeterError.outputTooLarge(tokens: 10_001, max: 10_000)) {
        try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 10_001)
    }
    #expect(try meter.status().reservedMicros == 0)
}

@Test func unknownUsageIsChargedTheWorstCase() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    let meter = try makeMeter(dir, clock)
    let ticket = try meter.begin(model: "m", inputTokens: 1_000, maxOutputTokens: 500)
    #expect(ticket.worstCaseMicros == 2_000)
    clock.advance(7)
    #expect(try !meter.finish(ticket, usage: nil))
    #expect(try meter.status().windowSpendMicros == 2_000)
    let line = try #require(try dir.lines().last)
    #expect(line["micros"] as? UInt64 == 2_000 && line["t"] as? UInt64 == meterStart + 7 && line["model"] as? String == "m")
}

@Test func costsRoundUpToTheNextMicroDollar() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let cheap = try PriceTable(["tiny": ModelPrice(inputMicrosPerMillion: 1, outputMicrosPerMillion: 1)])
    let meter = try makeMeter(dir, FakeClock(meterStart), prices: cheap)
    let ticket = try meter.begin(model: "tiny", inputTokens: 1, maxOutputTokens: 0)
    #expect(ticket.worstCaseMicros == 1)
    try meter.finish(ticket, usage: TokenUsage(input: 1, output: 0))
    #expect(try dir.lines().last?["micros"] as? UInt64 == 1)

    let p = ModelPrice(inputMicrosPerMillion: 1, outputMicrosPerMillion: 3)
    #expect(ModelMeter.cost(TokenUsage(input: 1_000_000, output: 0), p) == 1)
    #expect(ModelMeter.cost(TokenUsage(input: 1_000_001, output: 1), p) == 3)
    #expect(ModelMeter.cost(TokenUsage(input: 0, output: 0), p) == 0)
    #expect(ModelMeter.cost(TokenUsage(input: .max, output: 0), ModelPrice(inputMicrosPerMillion: 1_000_000_000, outputMicrosPerMillion: 0)) == nil)
}

@Test func aLedgerLineThatDoesNotParseStopsTheMeter() throws {
    let good = spend(meterStart - 5, 10)
    let bad = [
        "{not json",
        #"{"kind":"spend","micros":10,"model":"m","t":1,"prompt":"hi"}"#,
        #"{"kind":"spend","micros":10,"model":"m"}"#,
        #"{"kind":"refund","micros":10,"model":"m","t":1}"#,
        #"{"kind":"spend","micros":-10,"model":"m","t":1}"#,
        #"{"kind":"spend","micros":true,"model":"m","t":1}"#,
        #"{"kind":"spend","micros":1.5,"model":"m","t":1}"#,
        "",
        #"{"kind":"spend","micros":10,"mo"#,
    ]
    for line in bad {
        let dir = LedgerDir(); defer { dir.remove() }
        try dir.write([good, line, good])
        #expect(throws: MeterError.corruptLedger(line: 2), "\(line)") { try makeMeter(dir, FakeClock(meterStart)) }
    }
}

@Test func theLedgerIsPrivateAndHoldsOnlyFourKeys() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let meter = try makeMeter(dir, FakeClock(meterStart))
    let attributes = try FileManager.default.attributesOfItem(atPath: dir.url.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    try meter.finish(try meter.begin(model: "m", inputTokens: 10, maxOutputTokens: 10), usage: TokenUsage(input: 3, output: 4))
    try meter.resetCircuit(owner: InMemorySeeds(seed: try Ultron.generateSeed()))
    let lines = try dir.lines()
    #expect(lines.count == 2)
    for line in lines { #expect(Set(line.keys) == ["t", "kind", "micros", "model"]) }
    #expect(lines[0]["micros"] as? UInt64 == 11)
    // A restart reads back what the meter wrote.
    _ = try makeMeter(dir, FakeClock(meterStart))
}

@Test func aTicketIsSettledAtMostOnce() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let meter = try makeMeter(dir, FakeClock(meterStart))
    let ticket = try meter.begin(model: "m", inputTokens: 10, maxOutputTokens: 10)
    try meter.finish(ticket, usage: TokenUsage(input: 1, output: 1))
    #expect(throws: MeterError.unknownTicket) { try meter.finish(ticket, usage: TokenUsage(input: 1, output: 1)) }
    #expect(throws: MeterError.unknownTicket) { try meter.abandon(ticket) }
    let other = try meter.begin(model: "m", inputTokens: 10, maxOutputTokens: 10)
    try meter.abandon(other)
    #expect(throws: MeterError.unknownTicket) { try meter.finish(other, usage: nil) }
    #expect(try meter.status() == MeterStatus(windowSpendMicros: 3, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: false))
    #expect(try dir.lines().count == 1)
}

@Test func usageIsReadFromAllThreeResponseShapes() throws {
    let gemini = #"{"candidates":[],"usageMetadata":{"promptTokenCount":12,"candidatesTokenCount":34,"totalTokenCount":46}}"#
    #expect(TokenUsage.gemini(Data(gemini.utf8)) == TokenUsage(input: 12, output: 34))
    #expect(TokenUsage.gemini(["usageMetadata": ["promptTokenCount": 12, "candidatesTokenCount": 34, "thoughtsTokenCount": 6]])
            == TokenUsage(input: 12, output: 40))
    #expect(TokenUsage.gemini(["usageMetadata": ["promptTokenCount": 12]]) == nil)
    #expect(TokenUsage.gemini(["candidates": []]) == nil)

    let openAI = #"{"choices":[],"usage":{"prompt_tokens":5,"completion_tokens":7,"total_tokens":12}}"#
    #expect(TokenUsage.openAI(Data(openAI.utf8)) == TokenUsage(input: 5, output: 7))
    #expect(TokenUsage.openAI(["usage": ["prompt_tokens": 5]]) == nil)
    #expect(TokenUsage.openAI(["usage": ["prompt_tokens": 5, "completion_tokens": -1]]) == nil)

    let anthropic = #"{"content":[],"usage":{"input_tokens":9,"output_tokens":11}}"#
    #expect(TokenUsage.anthropic(Data(anthropic.utf8)) == TokenUsage(input: 9, output: 11))
    #expect(TokenUsage.anthropic(["usage": ["input_tokens": 9, "output_tokens": true]]) == nil)
    #expect(TokenUsage.anthropic(["usage": ["output_tokens": 11]]) == nil)
    #expect(TokenUsage.anthropic(Data("not json".utf8)) == nil)
    // Each shape reads only its own fields.
    #expect(TokenUsage.openAI(Data(anthropic.utf8)) == nil)
}

@Test func pricesAndSettingsAreValidated() throws {
    #expect(throws: MeterError.self) { try PriceTable(["": ModelPrice(inputMicrosPerMillion: 1, outputMicrosPerMillion: 1)]) }
    #expect(throws: MeterError.self) {
        try PriceTable([String(repeating: "x", count: 201): ModelPrice(inputMicrosPerMillion: 1, outputMicrosPerMillion: 1)])
    }
    #expect(throws: MeterError.self) { try PriceTable(["m": ModelPrice(inputMicrosPerMillion: 1_000_000_001, outputMicrosPerMillion: 1)]) }
    let table = try PriceTable([String(repeating: "x", count: 200): ModelPrice(inputMicrosPerMillion: 1_000_000_000, outputMicrosPerMillion: 0)])
    #expect(try JSONDecoder().decode(PriceTable.self, from: try JSONEncoder().encode(table)) == table)
    #expect(throws: (any Error).self) {
        try JSONDecoder().decode(PriceTable.self, from: Data(#"{"m":{"inputMicrosPerMillion":2000000000,"outputMicrosPerMillion":1}}"#.utf8))
    }

    for bad in [(0, 60, 1, 1, 1), (1, 59, 1, 1, 1), (1, 60, 0, 1, 1), (1, 60, 9, 1, 1), (1, 60, 1, 0, 1), (1, 60, 1, 1, 0),
                (1, 60, 2, UInt64.max, 1)] as [(UInt64, UInt64, UInt64, UInt64, UInt64)] {
        #expect(throws: MeterError.self) {
            try MeterSettings(capMicros: bad.0, windowSecs: bad.1, maxConcurrentCalls: bad.2, maxInputTokens: bad.3, maxOutputTokens: bad.4)
        }
    }
    let settings = try meterSettings()
    #expect(try JSONDecoder().decode(MeterSettings.self, from: try JSONEncoder().encode(settings)) == settings)
    #expect(throws: MeterError.self) {
        try JSONDecoder().decode(MeterSettings.self, from: Data(
            #"{"capMicros":0,"windowSecs":60,"maxConcurrentCalls":1,"maxInputTokens":1,"maxOutputTokens":1}"#.utf8))
    }
}
