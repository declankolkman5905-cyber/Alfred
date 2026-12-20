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
    #expect(try dir.lines().map { $0["kind"] as? String } == ["hold", "spend", "trip", "reset", "hold", "release"])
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

@Test func theLedgerIsPrivateAndHoldsOnlyNumbersAndIDs() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let meter = try makeMeter(dir, FakeClock(meterStart))
    let attributes = try FileManager.default.attributesOfItem(atPath: dir.url.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    try meter.finish(try meter.begin(model: "m", inputTokens: 10, maxOutputTokens: 10), usage: TokenUsage(input: 3, output: 4))
    try meter.resetCircuit(owner: InMemorySeeds(seed: try Ultron.generateSeed()))
    let lines = try dir.lines()
    #expect(lines.map { $0["kind"] as? String } == ["hold", "spend", "reset"])
    // Reset lines have the four keys; hold and spend lines add only the ticket id.
    #expect(Set(lines[2].keys) == ["t", "kind", "micros", "model"])
    for line in lines[0...1] {
        #expect(Set(line.keys) == ["t", "kind", "micros", "model", "ticket"])
        #expect(Ledger.isTicketID(try #require(line["ticket"] as? String)))
    }
    #expect(lines[0]["ticket"] as? String == lines[1]["ticket"] as? String)
    #expect(lines[0]["micros"] as? UInt64 == 30)
    #expect(lines[1]["micros"] as? UInt64 == 11)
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
    #expect(try dir.lines().map { $0["kind"] as? String } == ["hold", "spend", "hold", "release"])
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
    #expect(TokenUsage.anthropic(["usage": ["input_tokens": 9]]) == nil)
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

// MARK: - Review fixes

/// Settings with room for eight calls at once.
func wideSettings(cap: UInt64 = 1_000_000) throws -> MeterSettings {
    try MeterSettings(capMicros: cap, windowSecs: 3_600, maxConcurrentCalls: 8,
                      maxInputTokens: 1_000_000, maxOutputTokens: 10_000)
}

@Test func aTicketFromAnotherMeterIsRefused() throws {
    let dirA = LedgerDir(); defer { dirA.remove() }
    let dirB = LedgerDir(); defer { dirB.remove() }
    let clock = FakeClock(meterStart)
    let a = try makeMeter(dirA, clock)
    let b = try makeMeter(dirB, clock)
    let ticketA = try a.begin(model: "m", inputTokens: 100, maxOutputTokens: 100)
    let ticketB = try b.begin(model: "m", inputTokens: 10, maxOutputTokens: 10)
    #expect(throws: MeterError.unknownTicket) { try b.finish(ticketA, usage: TokenUsage(input: 1, output: 1)) }
    #expect(throws: MeterError.unknownTicket) { try b.abandon(ticketA) }
    #expect(try b.status().reservedMicros == 30)
    #expect(try b.finish(ticketB, usage: TokenUsage(input: 4, output: 5)) == false)
    #expect(try b.status() == MeterStatus(windowSpendMicros: 14, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: false))
    #expect(try dirB.lines().map { $0["kind"] as? String } == ["hold", "spend"])
    #expect(try dirB.lines().map { $0["micros"] as? UInt64 } == [30, 14])
    // A's ticket is still open on A.
    #expect(try a.status().reservedMicros == 300)
    try a.abandon(ticketA)
}

@Test func finishChargesWhatTheMeterRecordedNotTheTicketsFields() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let meter = try makeMeter(dir, FakeClock(meterStart))
    let real = try meter.begin(model: "m", inputTokens: 10, maxOutputTokens: 10)
    let forged = MeterTicket(id: real.id, meter: real.meter, model: "other", worstCaseMicros: 1)
    try meter.finish(forged, usage: nil)
    let line = try #require(try dir.lines().last)
    #expect(line["micros"] as? UInt64 == 30 && line["model"] as? String == "m")
}

@Test func aLedgerThatCannotBeWrittenStopsNewCallsUntilItCan() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    let meter = try makeMeter(dir, clock)
    let ticket = try meter.begin(model: "m", inputTokens: 10, maxOutputTokens: 10)
    do {
        #expect(chmod(dir.url.path, 0o400) == 0)
        defer { chmod(dir.url.path, 0o600) }
        clock.advance(3)
        // The call happened: finish charges it and returns normally.
        #expect(try meter.finish(ticket, usage: TokenUsage(input: 2, output: 3)) == false)
        #expect(try meter.status().windowSpendMicros == 8)
        #expect(throws: MeterError.ledgerUnwritable) { try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1) }
        #expect(throws: MeterError.ledgerUnwritable) { try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1) }
        // Only the call's hold line, written at begin, is on disk.
        #expect(try dir.lines().map { $0["kind"] as? String } == ["hold"])
    }
    try meter.abandon(try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1))
    #expect(try dir.lines().map { $0["kind"] as? String } == ["hold", "spend", "hold", "release"])
    let line = try dir.lines()[1]
    #expect(line["micros"] as? UInt64 == 8 && line["t"] as? UInt64 == meterStart + 3 && line["kind"] as? String == "spend")
    #expect(try meter.status().windowSpendMicros == 8)
}

@Test func aResetStartsANewPeriodInTheSameSession() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let meter = try makeMeter(dir, FakeClock(meterStart))
    #expect(try meter.finish(try meter.begin(model: "m", inputTokens: 100, maxOutputTokens: 100), usage: TokenUsage(input: 100, output: 5_000)))
    #expect(try meter.status().circuitOpen)
    try meter.resetCircuit(owner: InMemorySeeds(seed: try Ultron.generateSeed()))
    #expect(try meter.status() == MeterStatus(windowSpendMicros: 0, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: false))
    // A call costing the full cap fits.
    let full = try meter.begin(model: "m", inputTokens: 1_000_000, maxOutputTokens: 0)
    #expect(try meter.finish(full, usage: TokenUsage(input: 1_000_000, output: 0)) == false)
    #expect(try meter.status() == MeterStatus(windowSpendMicros: 1_000_000, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: false))
    #expect(try dir.lines().map { $0["kind"] as? String } == ["hold", "spend", "trip", "reset", "hold", "spend"])
}

@Test func aCallInFlightAtTheResetIsChargedToTheNewPeriod() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let meter = try makeMeter(dir, FakeClock(meterStart))
    let inFlight = try meter.begin(model: "m", inputTokens: 1_000, maxOutputTokens: 1_000)
    #expect(try meter.finish(try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1), usage: TokenUsage(input: 1, output: 5_000)))
    try meter.resetCircuit(owner: InMemorySeeds(seed: try Ultron.generateSeed()))
    #expect(try meter.status() == MeterStatus(windowSpendMicros: 0, reservedMicros: 3_000, capMicros: 1_000_000, circuitOpen: false))
    // It used more than it reserved: the new period's breaker opens.
    #expect(try meter.finish(inFlight, usage: TokenUsage(input: 1_000, output: 2_000)))
    #expect(try meter.status() == MeterStatus(windowSpendMicros: 5_000, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: true))
    // The in-flight call's hold is written again after the reset marker.
    #expect(try dir.lines().map { $0["kind"] as? String } == ["hold", "hold", "spend", "trip", "reset", "hold", "spend", "trip"])
    #expect(try dir.lines()[6]["micros"] as? UInt64 == 5_000)
}

/// An owner whose Face ID prompt stays up until the test releases it.
final class SlowOwner: SeedProvider, @unchecked Sendable {
    let asked = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    func withSeed<T>(reason: String, _ body: ([UInt8]) throws -> T) throws -> T {
        asked.signal()
        release.wait()
        return try body([UInt8](repeating: 7, count: 32))
    }
}

@Test func theMeterAnswersWhileTheOwnerAuthenticates() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let meter = try makeMeter(dir, FakeClock(meterStart))
    let owner = SlowOwner()
    let resetDone = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        _ = try? meter.resetCircuit(owner: owner)
        resetDone.signal()
    }
    #expect(owner.asked.wait(timeout: .now() + 10) == .success)
    let statusDone = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        _ = try? meter.status()
        statusDone.signal()
    }
    let answered = statusDone.wait(timeout: .now() + 3) == .success
    owner.release.signal()
    #expect(answered)
    #expect(resetDone.wait(timeout: .now() + 10) == .success)
    if !answered { _ = statusDone.wait(timeout: .now() + 10) }
    #expect(try dir.lines().map { $0["kind"] as? String } == ["reset"])
}

@Test func aDamagedLedgerIsKeptAndReplacedOnlyByTheOwner() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    try dir.write([spend(meterStart - 5, 10), "{not json"])
    let original = try Data(contentsOf: dir.url)
    #expect(throws: MeterError.corruptLedger(line: 2)) { try makeMeter(dir, clock) }
    let folder = dir.url.deletingLastPathComponent()

    #expect(throws: UltronError.denied(reason: "owner_not_authenticated")) {
        try ModelMeter.recoverDamagedLedger(at: dir.url, owner: NoOwner(), reason: "Recover", clock: clock.meterClock)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["ledger.jsonl"])
    #expect(try Data(contentsOf: dir.url) == original)
    #expect(throws: MeterError.corruptLedger(line: 2)) { try makeMeter(dir, clock) }

    let kept = try ModelMeter.recoverDamagedLedger(at: dir.url, owner: InMemorySeeds(seed: try Ultron.generateSeed()),
                                                   reason: "Recover", clock: clock.meterClock)
    #expect(kept == folder.appendingPathComponent("ledger.jsonl.damaged-\(meterStart)"))
    #expect(try Data(contentsOf: kept) == original)
    #expect((try FileManager.default.attributesOfItem(atPath: kept.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    let meter = try makeMeter(dir, clock)
    #expect(try meter.status() == MeterStatus(windowSpendMicros: 0, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: false))
    #expect(try dir.lines().map { $0["kind"] as? String } == ["reset"])
}

@Test func aFreeModelIsRefusedWhileTheBreakerIsOpen() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let prices = try PriceTable(["m": ModelPrice(inputMicrosPerMillion: 1_000_000, outputMicrosPerMillion: 2_000_000),
                                 "local": ModelPrice(inputMicrosPerMillion: 0, outputMicrosPerMillion: 0)])
    let meter = try makeMeter(dir, FakeClock(meterStart), prices: prices)
    #expect(try meter.finish(try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1), usage: TokenUsage(input: 1, output: 100)))
    #expect(throws: MeterError.circuitOpen) { try meter.begin(model: "local", inputTokens: 1, maxOutputTokens: 1) }
    #expect(try meter.status().reservedMicros == 0)
}

@Test func aWorstCaseThatOverflowsIsRefusedByBegin() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let settings = try MeterSettings(capMicros: 1_000_000, windowSecs: 3_600, maxConcurrentCalls: 1,
                                     maxInputTokens: UInt64.max - 1, maxOutputTokens: 1)
    let prices = try PriceTable(["dear": ModelPrice(inputMicrosPerMillion: PriceTable.maxPrice, outputMicrosPerMillion: 0)])
    let meter = try ModelMeter(settings: settings, prices: prices, ledgerURL: dir.url, clock: FakeClock(meterStart).meterClock)
    #expect(throws: MeterError.overflow) { try meter.begin(model: "dear", inputTokens: UInt64.max - 1, maxOutputTokens: 0) }
    #expect(try meter.status().reservedMicros == 0)
}

@Test func cacheAndToolUseTokensCountAsInput() throws {
    let anthropic = #"{"usage":{"input_tokens":9,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000,"output_tokens":11}}"#
    #expect(TokenUsage.anthropic(Data(anthropic.utf8)) == TokenUsage(input: 1_109, output: 11))
    let nulls = #"{"usage":{"input_tokens":0,"cache_creation_input_tokens":null,"cache_read_input_tokens":5,"output_tokens":11}}"#
    #expect(TokenUsage.anthropic(Data(nulls.utf8)) == TokenUsage(input: 5, output: 11))
    let allNull = #"{"usage":{"input_tokens":0,"cache_creation_input_tokens":null,"cache_read_input_tokens":null,"output_tokens":4}}"#
    #expect(TokenUsage.anthropic(Data(allNull.utf8)) == TokenUsage(input: 0, output: 4))
    #expect(TokenUsage.anthropic(Data(#"{"usage":{"input_tokens":1,"output_tokens":null}}"#.utf8)) == nil)
    #expect(TokenUsage.anthropic(["usage": ["input_tokens": 1, "cache_read_input_tokens": -1, "output_tokens": 1]]) == nil)
    #expect(TokenUsage.anthropic(["usage": ["input_tokens": UInt64.max, "cache_read_input_tokens": 1, "output_tokens": 1]])
            == TokenUsage(input: .max, output: 1))

    let gemini = #"{"usageMetadata":{"promptTokenCount":12,"toolUsePromptTokenCount":30,"cachedContentTokenCount":8,"candidatesTokenCount":34,"thoughtsTokenCount":6}}"#
    #expect(TokenUsage.gemini(Data(gemini.utf8)) == TokenUsage(input: 42, output: 40))
    #expect(TokenUsage.gemini(Data(#"{"usageMetadata":{"promptTokenCount":12,"toolUsePromptTokenCount":null,"candidatesTokenCount":34}}"#.utf8))
            == TokenUsage(input: 12, output: 34))
}

@Test func anExistingLedgerIsMadePrivate() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    try dir.write([spend(meterStart - 5, 10)])
    #expect(chmod(dir.url.path, 0o644) == 0)
    _ = try makeMeter(dir, FakeClock(meterStart))
    #expect((try FileManager.default.attributesOfItem(atPath: dir.url.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}

@Test func concurrentCallsAreAllChargedAndRecorded() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let meter = try ModelMeter(settings: try wideSettings(), prices: meterPrices, ledgerURL: dir.url,
                               clock: FakeClock(meterStart).meterClock)
    let failures = TallyCounter()
    DispatchQueue.concurrentPerform(iterations: 8) { thread in
        for i in 0..<50 {
            do {
                let ticket = try meter.begin(model: "m", inputTokens: 100, maxOutputTokens: 100)
                // Thread t's call i costs (t + 1) + 2 × i micro-dollars.
                try meter.finish(ticket, usage: TokenUsage(input: UInt64(thread + 1), output: UInt64(i)))
            } catch { failures.add() }
        }
    }
    // Σ over 8 threads of Σ_i ((t + 1) + 2i) = 50 × 36 + 8 × 2 × 1,225 = 21,400.
    #expect(failures.value == 0)
    #expect(try meter.status() == MeterStatus(windowSpendMicros: 21_400, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: false))
    let lines = try dir.lines()
    #expect(lines.count == 800)
    let spends = lines.filter { $0["kind"] as? String == "spend" }
    let holds = lines.filter { $0["kind"] as? String == "hold" }
    #expect(spends.count == 400 && holds.count == 400)
    #expect(spends.reduce(UInt64(0)) { $0 + (($1["micros"] as? UInt64) ?? 0) } == 21_400)
    // Every hold is settled by exactly one spend line, and every ticket id is distinct.
    let held = holds.compactMap { $0["ticket"] as? String }
    #expect(Set(held).count == 400 && Set(held) == Set(spends.compactMap { $0["ticket"] as? String }))
}

final class TallyCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

// MARK: - Second review fixes

@Test func anthropicUsageWithoutInputTokensIsUnknown() throws {
    // A streaming message_delta usage can carry only output_tokens: that is not a call with no input.
    #expect(TokenUsage.anthropic(Data(#"{"type":"message_delta","usage":{"output_tokens":11}}"#.utf8)) == nil)
    #expect(TokenUsage.anthropic(["usage": ["cache_read_input_tokens": 5, "output_tokens": 11]]) == nil)
    // Nor is an input_tokens that is not a count, JSON null included.
    #expect(TokenUsage.anthropic(Data(#"{"usage":{"input_tokens":null,"output_tokens":11}}"#.utf8)) == nil)
    for bad: Any in [NSNull(), -1, true, "9", 1.5] {
        #expect(TokenUsage.anthropic(["usage": ["input_tokens": bad, "output_tokens": 11]]) == nil, "\(bad)")
    }
    // The cache counts may still be missing or null.
    #expect(TokenUsage.anthropic(["usage": ["input_tokens": 9, "output_tokens": 11]]) == TokenUsage(input: 9, output: 11))
    let nullCache = #"{"usage":{"input_tokens":9,"cache_creation_input_tokens":null,"cache_read_input_tokens":null,"output_tokens":11}}"#
    #expect(TokenUsage.anthropic(Data(nullCache.utf8)) == TokenUsage(input: 9, output: 11))
}

@Test func aThoughtsCountThatIsNotACountIsUnknown() throws {
    for bad: Any in [-1, true, "6", 1.5, NSNull()] {
        let response: [String: Any] = ["usageMetadata": ["promptTokenCount": 12, "candidatesTokenCount": 34, "thoughtsTokenCount": bad]]
        #expect(TokenUsage.gemini(response) == nil, "\(bad)")
    }
    let null = #"{"usageMetadata":{"promptTokenCount":12,"candidatesTokenCount":34,"thoughtsTokenCount":null}}"#
    #expect(TokenUsage.gemini(Data(null.utf8)) == nil)
    // A missing one is 0.
    let missing = #"{"usageMetadata":{"promptTokenCount":12,"candidatesTokenCount":34}}"#
    #expect(TokenUsage.gemini(Data(missing.utf8)) == TokenUsage(input: 12, output: 34))
}

func kinds(_ dir: LedgerDir) throws -> [String?] { try dir.lines().map { $0["kind"] as? String } }

@Test func aRestartMidCallChargesTheHoldsWorstCase() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    let before = try makeMeter(dir, clock)
    #expect(try before.begin(model: "m", inputTokens: 700_000, maxOutputTokens: 0).worstCaseMicros == 700_000)
    // The app is killed mid-call; a fresh meter on the same ledger is the next launch.
    clock.advance(60)
    let after = try makeMeter(dir, clock)
    #expect(try after.status() == MeterStatus(windowSpendMicros: 700_000, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: false))
    #expect(throws: MeterError.refused(reason: "spend_exhausted")) { try after.begin(model: "m", inputTokens: 300_001, maxOutputTokens: 0) }
    #expect(try kinds(dir) == ["hold"])
    // The hold counts in its window: it ages out a window after it was written.
    clock.advance(3_539)
    #expect(try makeMeter(dir, clock).status().windowSpendMicros == 700_000)
    clock.advance(1)
    #expect(try makeMeter(dir, clock).status().windowSpendMicros == 0)
}

@Test func killedCallsThatReachTheCapOpenTheCircuitAtRestart() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    let before = try makeMeter(dir, clock)
    _ = try before.begin(model: "m", inputTokens: 600_000, maxOutputTokens: 0)
    _ = try before.begin(model: "m", inputTokens: 400_000, maxOutputTokens: 0)
    let after = try makeMeter(dir, clock)
    #expect(try after.status() == MeterStatus(windowSpendMicros: 1_000_000, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: true))
    #expect(throws: MeterError.circuitOpen) { try after.begin(model: "m", inputTokens: 1, maxOutputTokens: 0) }
}

@Test func aRestartAfterFinishChargesOnlyTheActualCost() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    let before = try makeMeter(dir, clock)
    let ticket = try before.begin(model: "m", inputTokens: 1_000, maxOutputTokens: 500)
    #expect(ticket.worstCaseMicros == 2_000)
    try before.finish(ticket, usage: TokenUsage(input: 100, output: 50))
    #expect(try makeMeter(dir, clock).status().windowSpendMicros == 200)
    let lines = try dir.lines()
    #expect(lines.map { $0["kind"] as? String } == ["hold", "spend"])
    #expect(lines[0]["ticket"] as? String == lines[1]["ticket"] as? String)
}

@Test func aRestartAfterAbandonChargesNothing() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    let before = try makeMeter(dir, clock)
    try before.abandon(try before.begin(model: "m", inputTokens: 1_000, maxOutputTokens: 500))
    #expect(try makeMeter(dir, clock).status().windowSpendMicros == 0)
    let lines = try dir.lines()
    #expect(lines.map { $0["kind"] as? String } == ["hold", "release"])
    #expect(lines[1]["micros"] as? UInt64 == 0)
    #expect(lines[0]["ticket"] as? String == lines[1]["ticket"] as? String)
}

@Test func aLedgerWithoutHoldLinesStillLoads() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    try dir.write([spend(meterStart - 100, 2_000_000), resetLine(meterStart - 50), spend(meterStart - 20, 100_000)])
    let meter = try makeMeter(dir, clock)
    #expect(try meter.status() == MeterStatus(windowSpendMicros: 100_000, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: false))
    // New lines follow the old ones, and a restart reads both.
    let open = try meter.begin(model: "m", inputTokens: 1_000, maxOutputTokens: 0)
    try meter.finish(try meter.begin(model: "m", inputTokens: 10, maxOutputTokens: 0), usage: TokenUsage(input: 10, output: 0))
    #expect(try makeMeter(dir, clock).status().windowSpendMicros == 101_010)
    try meter.abandon(open)
    #expect(try makeMeter(dir, clock).status().windowSpendMicros == 100_010)
}

@Test func aSpendLineNotYetWrittenLeavesTheWorstCaseAtRestart() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    let before = try makeMeter(dir, clock)
    let ticket = try before.begin(model: "m", inputTokens: 1_000, maxOutputTokens: 500)
    #expect(chmod(dir.url.path, 0o400) == 0)
    try before.finish(ticket, usage: TokenUsage(input: 100, output: 50))
    #expect(chmod(dir.url.path, 0o600) == 0)
    #expect(try makeMeter(dir, clock).status().windowSpendMicros == 2_000)
}

@Test func aHoldThatCannotBeWrittenRefusesTheCall() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let meter = try makeMeter(dir, FakeClock(meterStart))
    do {
        #expect(chmod(dir.url.path, 0o400) == 0)
        defer { chmod(dir.url.path, 0o600) }
        #expect(throws: MeterError.ledgerUnwritable) { try meter.begin(model: "m", inputTokens: 10, maxOutputTokens: 10) }
        #expect(throws: MeterError.ledgerUnwritable) { try meter.begin(model: "m", inputTokens: 10, maxOutputTokens: 10) }
        #expect(try meter.status().reservedMicros == 0)
    }
    // Nothing stayed reserved: both of the two concurrent slots are free.
    let a = try meter.begin(model: "m", inputTokens: 10, maxOutputTokens: 10)
    let b = try meter.begin(model: "m", inputTokens: 10, maxOutputTokens: 10)
    try meter.abandon(a)
    try meter.abandon(b)
    #expect(try kinds(dir) == ["hold", "hold", "release", "release"])
}

@Test func aReleaseLineThatCannotBeWrittenIsHeldUntilItCanBe() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    let meter = try makeMeter(dir, clock)
    let ticket = try meter.begin(model: "m", inputTokens: 10, maxOutputTokens: 10)
    do {
        #expect(chmod(dir.url.path, 0o400) == 0)
        defer { chmod(dir.url.path, 0o600) }
        try meter.abandon(ticket)
        #expect(try meter.status().reservedMicros == 0)
        #expect(throws: MeterError.ledgerUnwritable) { try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1) }
    }
    // Until the release is written, a restart charges the hold.
    #expect(try makeMeter(dir, clock).status().windowSpendMicros == 30)
    try meter.abandon(try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1))
    #expect(try kinds(dir) == ["hold", "release", "hold", "release"])
    #expect(try makeMeter(dir, clock).status().windowSpendMicros == 0)
}

@Test func aCallInFlightAtTheResetIsHeldInTheNewPeriodAcrossARestart() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    let meter = try makeMeter(dir, clock)
    let inFlight = try meter.begin(model: "m", inputTokens: 1_000, maxOutputTokens: 1_000)
    #expect(try meter.finish(try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1), usage: TokenUsage(input: 1, output: 5_000)))
    try meter.resetCircuit(owner: InMemorySeeds(seed: try Ultron.generateSeed()))
    // Killed before the in-flight call finishes: its worst case is charged to the new period.
    #expect(try makeMeter(dir, clock).status() == MeterStatus(windowSpendMicros: 3_000, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: false))
    #expect(try kinds(dir) == ["hold", "hold", "spend", "trip", "reset", "hold"])
    try meter.abandon(inFlight)
    #expect(try makeMeter(dir, clock).status().windowSpendMicros == 0)
}

func ticketLine(_ kind: String, _ t: UInt64, _ micros: UInt64, _ ticket: String) -> String {
    #"{"kind":"\#(kind)","micros":\#(micros),"model":"m","t":\#(t),"ticket":"\#(ticket)"}"#
}

@Test func ticketLinesAreReadStrictly() throws {
    let a = String(repeating: "0a", count: 16) + "-1", b = String(repeating: "0a", count: 16) + "-2"
    let c = String(repeating: "f9", count: 16) + "-18446744073709551615"
    let dir = LedgerDir(); defer { dir.remove() }
    // a is unsettled (500); b is spent (20); c is released (0); an old spend line counts (7).
    try dir.write([ticketLine("hold", meterStart - 9, 500, a), ticketLine("hold", meterStart - 8, 300, b),
                   ticketLine("spend", meterStart - 7, 20, b), ticketLine("hold", meterStart - 6, 40, c),
                   ticketLine("release", meterStart - 5, 0, c), spend(meterStart - 4, 7)])
    #expect(try makeMeter(dir, FakeClock(meterStart)).status().windowSpendMicros == 527)

    let good = spend(meterStart - 5, 10)
    let bad = [
        #"{"kind":"hold","micros":10,"model":"m","t":1}"#,
        #"{"kind":"release","micros":0,"model":"m","t":1}"#,
        #"{"kind":"hold","micros":10,"model":"m","t":1,"ticket":null}"#,
        ticketLine("hold", 1, 10, "write a poem about the sea"),
        ticketLine("hold", 1, 10, String(repeating: "0A", count: 16) + "-1"),
        ticketLine("hold", 1, 10, String(repeating: "0a", count: 16)),
        ticketLine("reset", 1, 0, a),
        ticketLine("trip", 1, 0, a),
        #"{"kind":"spend","micros":10,"model":"m","t":1,"ticket":7}"#,
        #"{"kind":"hold","micros":10,"model":"m","t":1,"ticket":"\#(a)","prompt":"hi"}"#,
    ]
    for line in bad {
        let dir = LedgerDir(); defer { dir.remove() }
        try dir.write([good, line, good])
        #expect(throws: MeterError.corruptLedger(line: 2), "\(line)") { try makeMeter(dir, FakeClock(meterStart)) }
    }
}

// MARK: - The breaker across restarts, and lines held in memory

@Test func anOpenBreakerSurvivesARestartUntilTheOwnerResets() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    let before = try makeMeter(dir, clock)
    #expect(try before.finish(try before.begin(model: "m", inputTokens: 100, maxOutputTokens: 100), usage: TokenUsage(input: 100, output: 5_000)))
    #expect(try kinds(dir) == ["hold", "spend", "trip"])
    // Far under the cap, and long after the spend has aged out: still open.
    clock.advance(10 * 3_600)
    let after = try makeMeter(dir, clock)
    #expect(try after.status() == MeterStatus(windowSpendMicros: 0, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: true))
    #expect(throws: MeterError.circuitOpen) { try after.begin(model: "m", inputTokens: 1, maxOutputTokens: 1) }
    #expect(throws: UltronError.denied(reason: "owner_not_authenticated")) { try after.resetCircuit(owner: NoOwner()) }
    #expect(try makeMeter(dir, clock).status().circuitOpen)
    try after.resetCircuit(owner: InMemorySeeds(seed: try Ultron.generateSeed()))
    #expect(try !after.status().circuitOpen)
    #expect(try !makeMeter(dir, clock).status().circuitOpen)
    #expect(try kinds(dir) == ["hold", "spend", "trip", "reset"])
}

@Test func aBreakerOpenedAtLaunchStaysOpenAfterTheSpendAgesOut() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    try dir.write([spend(meterStart - 10, 1_000_000)])
    #expect(try makeMeter(dir, clock).status().circuitOpen)
    #expect(try kinds(dir) == ["spend", "trip"])
    clock.advance(3_600)
    let later = try makeMeter(dir, clock)
    #expect(try later.status() == MeterStatus(windowSpendMicros: 0, reservedMicros: 0, capMicros: 1_000_000, circuitOpen: true))
    #expect(throws: MeterError.circuitOpen) { try later.begin(model: "m", inputTokens: 1, maxOutputTokens: 1) }
    // One trip line is enough: reopening an open breaker writes nothing.
    #expect(try kinds(dir) == ["spend", "trip"])
}

@Test func aTripLineThatCannotBeWrittenIsHeldUntilItCanBe() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let clock = FakeClock(meterStart)
    let meter = try makeMeter(dir, clock)
    let ticket = try meter.begin(model: "m", inputTokens: 100, maxOutputTokens: 100)
    do {
        #expect(chmod(dir.url.path, 0o400) == 0)
        defer { chmod(dir.url.path, 0o600) }
        #expect(try meter.finish(ticket, usage: TokenUsage(input: 100, output: 5_000)))
        #expect(meter.hasUnwrittenLines)
        #expect(try meter.status().circuitOpen)
    }
    // The next call writes the held spend and trip lines, then is refused by the breaker.
    #expect(throws: MeterError.circuitOpen) { try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1) }
    #expect(!meter.hasUnwrittenLines)
    #expect(try kinds(dir) == ["hold", "spend", "trip"])
    #expect(try makeMeter(dir, clock).status().circuitOpen)
}

@Test func hasUnwrittenLinesIsTrueOnlyWhileALineIsHeldInMemory() throws {
    let dir = LedgerDir(); defer { dir.remove() }
    let meter = try makeMeter(dir, FakeClock(meterStart))
    #expect(!meter.hasUnwrittenLines)
    let ticket = try meter.begin(model: "m", inputTokens: 10, maxOutputTokens: 10)
    #expect(!meter.hasUnwrittenLines)
    do {
        #expect(chmod(dir.url.path, 0o400) == 0)
        defer { chmod(dir.url.path, 0o600) }
        // A hold that cannot be written refuses the call and holds nothing.
        #expect(throws: MeterError.ledgerUnwritable) { try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1) }
        #expect(!meter.hasUnwrittenLines)
        try meter.finish(ticket, usage: TokenUsage(input: 2, output: 3))
        #expect(meter.hasUnwrittenLines)
        #expect(throws: MeterError.ledgerUnwritable) { try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1) }
        #expect(meter.hasUnwrittenLines)
    }
    try meter.abandon(try meter.begin(model: "m", inputTokens: 1, maxOutputTokens: 1))
    #expect(!meter.hasUnwrittenLines)
}
