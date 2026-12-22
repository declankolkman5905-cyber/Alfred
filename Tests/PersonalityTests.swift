import XCTest
@testable import Jarvis

/// The sarcasm, chaos and rudeness sliders.
final class PersonalityTests: XCTestCase {
    func testEveryLevelSaysSomethingAndTheCalmBlockComesLast() {
        XCTAssertEqual(Personality(0, 0, 0).prompt(.formal), "")
        var seen: Set<String> = []
        for n in 1...5 {
            for p in [Personality(n, 0, 0), Personality(0, n, 0), Personality(0, 0, n)] {
                let lines = p.prompt(.mix).components(separatedBy: "\n")
                XCTAssertEqual(lines.count, 3)
                XCTAssertEqual(lines.first, Personality.lead)   // over the free text above, which may say otherwise
                XCTAssertEqual(lines.last, Personality.calm)
                seen.insert(lines[1])
            }
        }
        XCTAssertEqual(seen.count, 15)
        XCTAssertEqual(Personality(0, 1, 0).prompt(.warm).components(separatedBy: "\n").dropFirst(2),
                       ["Be warm and gently encouraging.", Personality.calm])
        XCTAssertTrue(Personality.load(nil, manner: "dry").prompt(.dry).contains("never at the master's expense"))
        for word in ["messages", "emails", "money", "emergencies", "medical", "approvals", "slurs", "permission"] {
            XCTAssertTrue(Personality.calm.contains(word), word)
        }
    }

    func testOldChoicesKeepTheirMeaningAndBadLevelsFallBack() {
        XCTAssertEqual(Personality.load(nil, manner: nil), Personality(3, 2, 0))
        XCTAssertEqual(Personality.load(nil, manner: "formal"), Personality(0, 0, 0))
        XCTAssertEqual(Personality.load(nil, manner: "dry"), Personality(3, 1, 0))
        XCTAssertEqual(Personality.load(nil, manner: "warm"), Personality(0, 1, 0))
        XCTAssertEqual(Personality.load(nil, manner: "pirate"), Personality(0, 0, 0))
        XCTAssertEqual(Personality.load([9, -4, 5], manner: nil), Personality(5, 0, 5))
        for bad: Any in ["5", [1, 2], [1, 2, 3, 4], ["1", "2", "3"], 7] {
            XCTAssertEqual(Personality.load(bad, manner: nil), Personality(3, 2, 0), "\(bad)")
        }
    }

    /// A reply ending in "?" is taken as a question and reopens the microphone.
    func testNoConfirmationIsAQuestion() {
        for n in 0...5 {
            for p in [Personality(n, 0, 0), Personality(0, n, 0), Personality(0, 0, n)] {
                XCTAssertFalse(p.confirmation.hasSuffix("?"), p.confirmation)
            }
        }
    }

    func testOnlyWholeClearRequestsChangeTheTone() {
        let now = Personality(3, 2, 1)
        let asked: [(String, Personality)] = [
            ("be more sarcastic", Personality(4, 2, 1)), ("could you be a bit less sarcastic", Personality(2, 2, 1)),
            ("less chaos", Personality(3, 1, 1)), ("be more unhinged", Personality(3, 3, 1)),
            ("be ruder", Personality(3, 2, 2)), ("be less rude", Personality(3, 2, 0)),
            ("be nice again", Personality(1, 2, 0)), ("sarcasm five", Personality(5, 2, 1)),
            ("set the chaos level to 0", Personality(3, 0, 1)), ("rudeness zero", Personality(3, 2, 0)),
            ("back to normal", Personality(3, 2, 0)),
            ("more sarcastic", Personality(4, 2, 1)), ("less sarcastic", Personality(2, 2, 1)),
            ("a bit less sarcasm", Personality(2, 2, 1)), ("be even more sarcastic", Personality(4, 2, 1)),
            ("be nicer", Personality(1, 2, 0)), ("stop being rude", Personality(3, 2, 0)),
        ]
        for (words, expected) in asked { XCTAssertEqual(now.changed(by: words), expected, words) }
        XCTAssertEqual(Personality(5, 0, 0).changed(by: "be more sarcastic"), Personality(5, 0, 0))
        for words in ["that was rude", "my boss is more sarcastic", "be more sarcastic in the email to sam", "why be ruder",
                      "is there more chaos today", "sarcasm five stars", "set a timer for five", "get the thermostat back to normal", "be nice to sam",
                      "ruder", "stop being rude to sam", "be nicer to my mum", "more sarcastic than sam"] {
            XCTAssertNil(now.changed(by: words), words)
        }
    }

    func testTheSampleChangesWithEverySlider() {
        let lines = (0...5).flatMap { n in [Personality(n, 0, 0).sample, Personality(0, n, 0).sample, Personality(0, 0, n).sample] }
        XCTAssertEqual(Set(lines).count, 16)   // 0/0/0 comes up three times
    }

    /// The whole way: said, confirmed without any AI service, kept after a restart, sent with the next question with the calm block after it.
    @MainActor func testASpokenRequestIsKeptAndReachesTheBrain() async {
        let s = Settings.shared
        let (levels, manner) = (s.levels, s.mannerRaw)
        defer { s.levels = levels; s.mannerRaw = manner }
        s.choose(.formal)
        let quiet = await Agent.systemPrompt("hi", imageNote: "", extra: "", includePrivateContext: false, session: ToolSession())
        XCTAssertFalse(quiet.contains(Personality.calm))

        let reply = await Assistant.shared.answer("Alfred, be ruder please.", speak: false)
        XCTAssertEqual(reply, "Sarcasm zero, chaos zero, rudeness one. Very good, master.")
        XCTAssertEqual(Settings().levels, Personality(0, 0, 1))
        XCTAssertEqual(Settings().manner, .mix)
        let loud = await Agent.systemPrompt("hi", imageNote: "", extra: "", includePrivateContext: false, session: ToolSession())
        XCTAssertTrue(loud.contains(Personality.rudenessLines[0] + "\n" + Personality.calm))

        // My own mix keeps the sliders, also over a restart.
        s.choose(.dry)
        UserDefaults.standard.removeObject(forKey: Personality.key)
        s.choose(.mix)
        XCTAssertEqual(Settings().levels, Personality(3, 1, 0))

        s.choose(.dry)
        XCTAssertEqual(Settings().levels, Personality(3, 1, 0))
        s.setPersonality(Personality(0, 0, 0))
        XCTAssertEqual(s.manner, .formal)

        s.setPersonality(Personality(5, 5, 5))
        // A draft is written under this same prompt, so only the calm block keeps the tone out of it: it must follow every level.
        let wild = await Agent.systemPrompt("hi", imageNote: "", extra: "", includePrivateContext: false, session: ToolSession())
        let after = wild.components(separatedBy: Personality.calm)
        XCTAssertEqual(after.count, 2)
        for line in [Personality.sarcasmLines[4], Personality.chaosLines[4], Personality.rudenessLines[4]] {
            XCTAssertTrue(after[0].contains(line), line)
            XCTAssertFalse(after.last?.contains(line) ?? true, line)
        }
        for word in ["messages", "emails", "calendar"] { XCTAssertTrue(Personality.calm.contains(word), word) }
    }
}
