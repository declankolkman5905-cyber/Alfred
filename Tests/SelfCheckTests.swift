import XCTest
import UltronKit
@testable import Jarvis

/// "Check yourself": what the states say, the short spoken line and which sentences ask for it.
final class SelfCheckTests: XCTestCase {
    private func row(_ id: String, _ facts: SelfCheck.Facts) -> CheckResult { SelfCheck.results(facts).first { $0.id == id }! }

    private func allGood() -> SelfCheck.Facts {
        var f = SelfCheck.Facts()
        for p in SelfCheck.Permission.allCases { f.access[p] = .granted }
        f.offlineSpeech = true; f.passcode = true; f.online = true
        f.services = [.init(provider: .gemini, ready: true, chosen: true, mayCharge: false),
                      .init(provider: .openai, ready: false, chosen: false, mayCharge: true)]
        f.voice = .automatic; f.screen = .never; f.ultron = .ready; f.freeGB = 20; f.signingLeft = 6 * 86_400
        return f
    }

    func testEveryStateOfEveryCheckHasASentence() {
        var all: [SelfCheck.Facts] = [SelfCheck.Facts(), allGood()]
        for a in SelfCheck.Access.allCases {
            var f = SelfCheck.Facts()
            for p in SelfCheck.Permission.allCases { f.access[p] = a }
            all.append(f)
        }
        for b in [true, false] {
            var f = SelfCheck.Facts(); f.offlineSpeech = b; f.passcode = b; f.online = b
            for p in Provider.allCases {
                for ready in [true, false] {
                    for chosen in [true, false] { f.services.append(.init(provider: p, ready: ready, chosen: chosen, mayCharge: b)) }
                }
            }
            f.othersMayStepIn = b
            all.append(f)
        }
        for v in SelfCheck.VoiceState.allCases { var f = SelfCheck.Facts(); f.voice = v; all.append(f) }
        for s: ShareState in [.noExtension, .noFolder, .never, .starting, .noPicture, .ended, .lost, .unseen, .live(still: 1)] {
            var f = SelfCheck.Facts(); f.screen = s; all.append(f)
        }
        for m in SelfCheck.Meter.allCases {
            var f = allGood(); f.voice = .cloud; f.voiceMeter = m
            f.services = [.init(provider: .gemini, ready: true, chosen: true, mayCharge: false, meter: m)]
            all.append(f)
        }
        for u: OwnerKeyStatus in [.ready, .needsReset, .notSetUp, .unavailable] { var f = SelfCheck.Facts(); f.ultron = u; all.append(f) }
        for n in [-1.0, 0, 0.1, 0.5, 1, 100, 200_000, 600_000] { var f = SelfCheck.Facts(); f.freeGB = n; f.signingLeft = n; all.append(f) }
        for f in all {
            let results = SelfCheck.results(f)
            for r in results {
                XCTAssertFalse(r.name.isEmpty, r.id)
                XCTAssertTrue(r.sentence.hasSuffix("."), r.id + ": " + r.sentence)
                XCTAssertLessThanOrEqual(r.sentence.count, 100, r.sentence)
            }
            XCTAssertEqual(results.map(\.state.rawValue), results.map(\.state.rawValue).sorted(), "problems first")
        }
    }

    func testARefusedPermissionAndANeverAskedOneAreToldApart() {
        for p in SelfCheck.Permission.allCases {
            var never = allGood(), refused = allGood()
            never.access[p] = .never
            refused.access[p] = .refused
            XCTAssertEqual(row(p.rawValue, never).fix, .ask, p.name)
            XCTAssertEqual(row(p.rawValue, refused).fix, .settings, p.name)
            XCTAssertNotEqual(row(p.rawValue, never).sentence, row(p.rawValue, refused).sentence, p.name)
            XCTAssertEqual(row(p.rawValue, never).state, .needsYou, p.name)
            XCTAssertEqual(row(p.rawValue, refused).state, p.essential ? .needsYou : .offByChoice, p.name)
        }
    }

    func testAServiceWithoutAKeyOrThatMayChargeIsNeverCalledGood() {
        var f = allGood()
        f.services = [.init(provider: .gemini, ready: false, chosen: true, mayCharge: false),
                      .init(provider: .anthropic, ready: true, chosen: false, mayCharge: true)]
        XCTAssertEqual(row("ai.gemini", f).state, .needsYou)
        XCTAssertEqual(row("ai.anthropic", f).state, .offByChoice)
    }

    func testAServiceTheMeterWouldRefuseIsNeverCalledGood() {
        for m in SelfCheck.Meter.allCases where m != .open {
            var f = allGood()
            f.services = [.init(provider: .gemini, ready: true, chosen: true, mayCharge: false, meter: m),
                          .init(provider: .openrouter, ready: true, chosen: false, mayCharge: false, meter: m)]
            f.voice = .cloud; f.voiceMeter = m
            XCTAssertEqual(row("ai.gemini", f).state, .needsYou)
            XCTAssertEqual(row("ai.openrouter", f).state, .offByChoice)
            XCTAssertEqual(row("voice", f).state, .needsYou)
            XCTAssertTrue(SelfCheck.summary(SelfCheck.results(f)).hasPrefix("Two things need you"))
        }
    }

    func testTheMeterIsReadAsItWouldAnswerACall() throws {
        let keys = ["gemini:a", "gemini:b"]
        let free = ModelPrice(inputMicrosPerMillion: 0, outputMicrosPerMillion: 0)
        let paid = ModelPrice(inputMicrosPerMillion: 5, outputMicrosPerMillion: 5)
        var snap = SpendSnapshot()
        func seen(freeOnly: Bool = true) -> SelfCheck.Meter { SelfCheck.meter(keys, snap, freeOnly: freeOnly) }
        XCTAssertEqual(seen(), .noLimits)
        snap.settings = try MeterSettings(capMicros: 1_000_000, windowSecs: 3600, maxConcurrentCalls: 4,
                                          maxInputTokens: 1000, maxOutputTokens: 1000)
        XCTAssertEqual(seen(), .noPrice)
        snap.prices = ["gemini:b": paid]
        XCTAssertEqual(seen(), .notFree)
        XCTAssertEqual(seen(freeOnly: false), .open)
        snap.prices["gemini:a"] = free
        XCTAssertEqual(seen(), .open)
        snap.problem = "Damaged."
        XCTAssertEqual(seen(), .stopped)
    }

    /// A new install has no cap, so neither the pasted key nor the online voice can be used yet.
    @MainActor func testOnANewInstallWhatIsReadSaysTheMeterRefuses() async {
        let s = Settings.shared
        let was = (s.voiceEngine, s.providerRaw)
        defer { (s.voiceEngine, s.providerRaw) = was }
        (s.voiceEngine, s.providerRaw) = ("elevenlabs", "gemini")
        let f = await SelfCheck.read()
        XCTAssertEqual(f.services.first { $0.chosen }?.meter, .noLimits)
        XCTAssertEqual(f.voiceMeter, .noLimits)
    }

    func testAShareThatIsNotOnIsNeverToldToStop() {
        for s: ShareState in [.lost, .unseen] {
            var f = allGood(); f.screen = s
            XCTAssertEqual(row("screen", f).state, .offByChoice)
            XCTAssertFalse(row("screen", f).sentence.contains("Stop sharing"), row("screen", f).sentence)
        }
    }

    func testAllWellIsSaidOnlyWhenNothingIsWrongOrUnknown() {
        XCTAssertEqual(SelfCheck.summary(SelfCheck.results(allGood())), "All is well, master.")
        var f = allGood()
        f.ultron = nil
        XCTAssertEqual(SelfCheck.summary(SelfCheck.results(f)), "Nothing needs you, master. I couldn't check ULTRON.")
        f.access[.microphone] = .never
        f.screen = .noExtension
        XCTAssertTrue(SelfCheck.summary(SelfCheck.results(f)).hasPrefix("Two things need you, master: Screen sharing and Microphone."))
    }

    func testTheSpokenLineStaysShortWithFifteenProblems() {
        let many = (1...15).map { CheckResult(id: "\($0)", name: "Thing \($0)", icon: "key", state: .needsYou, sentence: "Do something.") }
        let line = SelfCheck.summary(many)
        XCTAssertTrue(line.hasPrefix("15 things need you, master: Thing 1, Thing 2 and 13 more."), line)
        XCTAssertLessThanOrEqual(line.count, 160, line)
        XCTAssertLessThanOrEqual(line.filter { $0 == "." }.count, 3, line)
    }

    @MainActor func testWholeSentencesThatAskForTheCheck() {
        for words in ["Alfred, check yourself.", "check yourself", "Are you working?", "are you working properly, master",
                      "run a self check", "Run a self-check, please.", "run self-test", "Hey Alfred, can you check yourself?",
                      "do a system check now", "run diagnostics", "self check"] {
            XCTAssertTrue(SelfCheck.isRequest(Assistant.nameless(words)), words)
        }
        for words in ["check my calendar", "are you working on it", "check yourself before you send that",
                      "are you working tomorrow", "remind me to run a self check", "don't check yourself", "check",
                      "run a self check on my car", "is everything working at the office", "check the weather"] {
            XCTAssertFalse(SelfCheck.isRequest(Assistant.nameless(words)), words)
        }
    }

    /// No key, no network: he still answers, from the iPhone alone, and prepares no action.
    @MainActor func testAskingIsAnsweredWithoutAnyAIService() async {
        let answer = await Assistant.shared.answer("Alfred, check yourself", speak: false)
        XCTAssertTrue(answer.contains("master"), answer)
        XCTAssertTrue(answer.contains("Self-check"), answer)
        XCTAssertNil(Assistant.shared.pendingAction)
    }
}
