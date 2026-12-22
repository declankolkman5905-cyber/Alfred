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
                XCTAssertEqual(lines.count, 2)
                XCTAssertEqual(lines.last, Personality.calm)
                seen.insert(lines[0])
            }
        }
        XCTAssertEqual(seen.count, 15)
        XCTAssertEqual(Personality(0, 1, 0).prompt(.warm).components(separatedBy: "\n").dropFirst(),
                       ["Be warm and gently encouraging.", Personality.calm])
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

    func testOnlyWholeClearRequestsChangeTheTone() {
        let now = Personality(3, 2, 1)
        let asked: [(String, Personality)] = [
            ("be more sarcastic", Personality(4, 2, 1)), ("could you be a bit less sarcastic", Personality(2, 2, 1)),
            ("less chaos", Personality(3, 1, 1)), ("be more unhinged", Personality(3, 3, 1)),
            ("be ruder", Personality(3, 2, 2)), ("be less rude", Personality(3, 2, 0)),
            ("be nice again", Personality(1, 2, 0)), ("sarcasm five", Personality(5, 2, 1)),
            ("set the chaos level to 0", Personality(3, 0, 1)), ("rudeness zero", Personality(3, 2, 0)),
            ("back to normal", Personality(3, 2, 0)),
        ]
        for (words, expected) in asked { XCTAssertEqual(now.changed(by: words), expected, words) }
        XCTAssertEqual(Personality(5, 0, 0).changed(by: "be more sarcastic"), Personality(5, 0, 0))
        for words in ["that was rude", "my boss is more sarcastic", "be more sarcastic in the email to sam", "why be ruder",
                      "is there more chaos today", "sarcasm five stars", "set a timer for five", "get the thermostat back to normal", "be nice to sam"] {
            XCTAssertNil(now.changed(by: words), words)
        }
    }

    func testTheSampleChangesWithEverySlider() {
        let lines = (0...5).flatMap { n in [Personality(n, 0, 0).sample, Personality(0, n, 0).sample, Personality(0, 0, n).sample] }
        XCTAssertEqual(Set(lines).count, 16)   // 0/0/0 comes up three times
    }

    /// The whole way: said, confirmed without any AI service, kept after a restart, sent with the next question, and not put in a draft's instructions.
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
        let drafting = Tools.specs.filter { ["send_message", "send_email", "create_event", "create_reminder"].contains($0.name) }
        XCTAssertEqual(drafting.count, 4)
        for line in Personality.sarcasmLines + Personality.chaosLines + Personality.rudenessLines {
            XCTAssertFalse(drafting.contains { $0.description.contains(line) }, line)
        }
    }
}
