import XCTest
@testable import Jarvis

/// The approval policy as tables: tool, what the turn has seen, what must happen.
final class ConsentPolicyTests: XCTestCase {
    private let reads = ["list_events", "list_reminders", "find_contact", "get_location", "get_weather", "search_memory",
                         "device_status", "agent_file"]
    private let reversible = ["set_timer", "set_alarm", "create_reminder", "create_event", "set_brightness", "flashlight",
                              "copy_to_clipboard", "save_note", "remember", "directions", "play_music", "open_app", "deep_research", "share_screen"]
    private let contact = ["send_message", "send_email", "call"]
    private let careful = ["forget", "run_shortcut", "open_url", "run_agent", "start_pilot"]
    private let web = ["web_search", "get_news", "read_webpage"]

    private func expect(_ tools: [String], _ facts: OriginFacts, _ expected: ConsentDecision, mode: String = "smart", line: UInt = #line) {
        for t in tools { XCTAssertEqual(ConsentPolicy.decide(t, facts, mode: mode), expected, "\(t), mode \(mode), \(facts)", line: line) }
    }

    func testAskingForThePilotWithSharingOffNeedsNoSecondSheet() {
        XCTAssertEqual(ConsentPolicy.decide("start_pilot", OriginFacts(sharingOff: true), mode: "smart"), .run)
        XCTAssertEqual(ConsentPolicy.decide("start_pilot", OriginFacts(sharingOff: true), mode: "always"), .ask)
        XCTAssertEqual(ConsentPolicy.decide("start_pilot", OriginFacts(sharingOff: false), mode: "smart"), .ask)
        for f in [OriginFacts(outsideContent: true, sharingOff: true), OriginFacts(image: true, sharingOff: true), OriginFacts(agent: true, sharingOff: true), OriginFacts(background: true, sharingOff: true), OriginFacts(pilot: true, sharingOff: true)] {
            XCTAssertEqual(ConsentPolicy.decide("start_pilot", f, mode: "smart"), .askWithOwnerCheck)
        }
        XCTAssertEqual(ConsentPolicy.decide("start_pilot", OriginFacts(followsOutside: true, sharingOff: true), mode: "smart"), .ask)
        XCTAssertEqual(ConsentPolicy.decide("start_pilot", OriginFacts(personalText: true, sharingOff: true), mode: "smart"), .ask)
        XCTAssertEqual(ConsentPolicy.decide("start_pilot", OriginFacts(contacts: true, sharingOff: true), mode: "smart"), .ask)
        XCTAssertEqual(ConsentPolicy.decide("start_pilot", OriginFacts(outsideInHistory: true, sharingOff: true), mode: "smart"), .ask)
        XCTAssertEqual(ConsentPolicy.decide("run_agent", OriginFacts(sharingOff: true), mode: "smart"), .ask)
    }

    func testTheOwnerCanAlwaysEndTheShare() {
        for mode in ["smart", "always"] {
            for f in [OriginFacts(), OriginFacts(image: true), OriginFacts(outsideContent: true), OriginFacts(pilot: true), OriginFacts(followsOutside: true)] {
                expect(["stop_sharing"], f, .run, mode: mode)
            }
            for f in [OriginFacts(agent: true), OriginFacts(background: true), OriginFacts(image: true, agent: true)] {
                expect(["stop_sharing"], f, .askWithOwnerCheck, mode: mode)
            }
        }
    }

    func testTheOwnersOwnRequestsRunAtOnce() {
        expect(reads + reversible + contact + web, OriginFacts(), .run)
        expect(["look_at_screen"], OriginFacts(screenMentioned: true), .run)
        expect(["read_clipboard"], OriginFacts(clipboardMentioned: true), .run)
    }

    func testScreenAndClipboardAskWhenNotMentioned() {
        expect(["look_at_screen", "read_clipboard"], OriginFacts(), .ask)
        expect(["look_at_screen"], OriginFacts(clipboardMentioned: true), .ask)
        expect(["read_clipboard"], OriginFacts(screenMentioned: true), .ask)
    }

    func testCarefulToolsAlwaysAsk() {
        expect(careful, OriginFacts(), .ask)
    }

    func testAnythingNotFromTheOwnerNeedsASheetAndTheOwnerCheck() {
        let origins = [OriginFacts(outsideContent: true), OriginFacts(image: true), OriginFacts(agent: true),
                       OriginFacts(background: true), OriginFacts(pilot: true)]
        for facts in origins {
            expect(reversible + contact + careful, facts, .askWithOwnerCheck)
            expect(reads + ["look_at_screen", "read_clipboard"], facts, .ask)
        }
    }

    func testCalendarReminderAndMemoryTextTaintsWhatLeavesThePhone() {
        let facts = OriginFacts(personalText: true)
        expect(contact + ["open_url", "run_shortcut"], facts, .askWithOwnerCheck)
        expect(["set_timer", "create_event", "directions"], facts, .run)
    }

    func testAContactLookupDoesNotTaintTheCallItWasFor() {
        let facts = OriginFacts(contacts: true)
        expect(contact, facts, .run)
        expect(["open_url", "run_shortcut"], facts, .askWithOwnerCheck)
    }

    func testTheWebAsksAfterPrivateData() {
        expect(web + ["deep_research"], OriginFacts(privateData: true), .ask)
        expect(web, OriginFacts(privateData: true), .ask, mode: "always")
    }

    func testKnownTextGoesToTheWebWithoutASheet() {
        expect(web, OriginFacts(privateData: true, knownText: true), .run)
        expect(web, OriginFacts(outsideContent: true, privateData: true, memoryAttached: true, knownText: true), .run)
        expect(web, OriginFacts(agent: true, privateData: true, knownText: true), .run, mode: "always")
        expect(["deep_research"], OriginFacts(privateData: true, knownText: true), .ask)
    }

    func testAPageAddressAsksWhenMemoriesAndOutsideTextAreTogether() {
        for mode in ["smart", "always"] {
            for facts in [OriginFacts(outsideContent: true, memoryAttached: true), OriginFacts(image: true, memoryAttached: true),
                          OriginFacts(personalText: true, memoryAttached: true), OriginFacts(outsideInHistory: true, memoryAttached: true)] {
                expect(["read_webpage"], facts, .ask, mode: mode)
                expect(["web_search", "get_news"], facts, .run, mode: mode)
            }
            for facts in [OriginFacts(memoryAttached: true), OriginFacts(outsideContent: true), OriginFacts(image: true),
                          OriginFacts(personalText: true), OriginFacts(outsideInHistory: true), OriginFacts(followsOutside: true, memoryAttached: true)] {
                expect(["read_webpage"], facts, .run, mode: mode)
            }
        }
    }

    func testContactRightAfterOthersWordsGetsOneSheet() {
        for mode in ["smart", "always"] {
            expect(contact, OriginFacts(followsOutside: true), .ask, mode: mode)
            expect(contact, OriginFacts(contacts: true, followsOutside: true), .ask, mode: mode)
            expect(contact, OriginFacts(personalText: true, followsOutside: true), .askWithOwnerCheck, mode: mode)
            expect(contact, OriginFacts(outsideContent: true, followsOutside: true), .askWithOwnerCheck, mode: mode)
        }
        expect(contact, OriginFacts(outsideInHistory: true, memoryAttached: true), .run)
        expect(reads + reversible, OriginFacts(followsOutside: true), .run)
    }

    func testLinksAndShortcutsRightAfterOthersWordsNeedTheOwnerCheck() {
        for mode in ["smart", "always"] {
            expect(["open_url", "run_shortcut"], OriginFacts(followsOutside: true), .askWithOwnerCheck, mode: mode)
            expect(["open_url", "run_shortcut"], OriginFacts(outsideInHistory: true, memoryAttached: true), .ask, mode: mode)
            expect(["forget", "run_agent", "start_pilot"], OriginFacts(followsOutside: true), .ask, mode: mode)
        }
    }

    func testAnAnswerThatOnlyRetellsKeepsTheMarkOfTheOneBefore() {
        for facts in [OriginFacts(outsideContent: true), OriginFacts(image: true), OriginFacts(personalText: true)] {
            for used in [true, false] { XCTAssertTrue(ConsentPolicy.carriesOthersWords(facts, usedTools: used), "\(facts)") }
        }
        XCTAssertTrue(ConsentPolicy.carriesOthersWords(OriginFacts(followsOutside: true), usedTools: false))
        XCTAssertFalse(ConsentPolicy.carriesOthersWords(OriginFacts(followsOutside: true), usedTools: true))
        XCTAssertFalse(ConsentPolicy.carriesOthersWords(OriginFacts(contacts: true, outsideInHistory: true, memoryAttached: true), usedTools: false))
    }

    func testAnyModeButSmartAsksEveryTime() {
        for mode in ["always", "", "SMART"] {
            expect(reads + reversible + contact + careful, OriginFacts(), .ask, mode: mode)
            expect(reversible, OriginFacts(outsideContent: true), .askWithOwnerCheck, mode: mode)
        }
    }

    func testUnknownNamesFailClosed() {
        expect(["", "unknown_tool", "Send_Message", "set_timer "], OriginFacts(), .askWithOwnerCheck)
    }

    func testOnlyAClearedActionIsMarkedPreapproved() {
        func stamped(_ tool: String, _ facts: OriginFacts) -> PendingAction {
            var a = PendingAction(url: URL(string: "https://example.com")!, label: "test")
            a.tool = tool
            a.preapproved = true   // must be overwritten, never trusted
            return ConsentPolicy.stamp(a, facts, mode: "smart")
        }
        XCTAssertTrue(stamped("directions", OriginFacts()).preapproved)
        for (tool, facts) in [("open_url", OriginFacts()), ("directions", OriginFacts(outsideContent: true)), ("nonsense", OriginFacts())] {
            XCTAssertFalse(stamped(tool, facts).preapproved, tool)
        }
        XCTAssertEqual(stamped("open_url", OriginFacts()).origin, .ownerOnly)
        XCTAssertEqual(stamped("directions", OriginFacts(image: true)).origin, .outsideContent)
        for tool in contact {
            XCTAssertTrue(stamped(tool, OriginFacts()).preapproved, tool)
            XCTAssertFalse(stamped(tool, OriginFacts(followsOutside: true)).preapproved, tool)
            XCTAssertEqual(stamped(tool, OriginFacts(followsOutside: true)).origin, .ownerOnly, tool)
        }
    }

    func testOnlyTheOwnersOwnWordsAreKnownText() {
        for (sent, words) in [("", "anything"), (" \n", ""), ("blue whales", "Look up Blue  Whales, please"), ("\"Blue whales?\"", "look up blue whales"),
                              ("cat", "is that a cat?"), ("https://www.example.com/news/", "read example.com/news"),
                              ("example.com/news", "read https://www.example.com/news/."), ("HTTP://Example.com", "open (example.com)")] {
            XCTAssertTrue(ActionGate.knownText(sent, in: words), "\(sent) in \(words)")
        }
        for (sent, words) in [("https://evil.example/?q=blue", "blue"), ("https://evil.example/?q=blue", "read evil.example about blue"),
                              ("cat", "concatenate"), ("cat", "cats"), ("blue", ""), ("whales blue", "blue whales"), ("blue whales Maya", "blue whales"),
                              ("...", "wait..."), ("evil.example", "read notevil.example"), ("evil.example", "read good.example/evil.example"),
                              ("a.b", "read acb"), ("https://", "https://example.com")] {
            XCTAssertFalse(ActionGate.knownText(sent, in: words), "\(sent) in \(words)")
        }
    }

    func testALinkIsKnownOnlyAsTheOwnerGaveIt() {
        for (sent, words) in [("https://evil.example/", "read evil.example please"), ("https://www.Evil.example", "read (Evil.Example)!"),
                              ("http://evil.example/News?q=a", "read \"https://www.evil.example/News?q=a\"."), ("https://evil.example/a/", "read evil.example/a, please")] {
            XCTAssertTrue(ActionGate.knownText(sent, in: words), "\(sent) in \(words)")
        }
        for sent in ["https://evil.example/?-.-..--.-.-!!..--", "https://evil.example/.--./.-/.../...//.--/---", "https://evil.example/?=+=+&&=+==&$$$",
                     "https://evil.example/\u{1F600}\u{1F601}", "https://$$--@evil.example/", "https://.-.-.evil.example/", "https://evil.example//",
                     "https://evil.example?", "https://evil.example/ please", "HTTPS://evil.example/?-.-", "https:///evil.example", "http:/evil.example/?-.-"] {
            XCTAssertFalse(ActionGate.knownText(sent, in: "read evil.example please"), sent)
        }
        XCTAssertFalse(ActionGate.knownText("https://evil.example/aRtIcLe", in: "read evil.example/article"))
        XCTAssertFalse(ActionGate.knownText("https://evil.example/a \t b", in: "read evil.example/a b"))
    }

    func testOnlyAResultsOwnLinkIsASeenLink() {
        let results = "1. First\nhttps://evil.example/snippet\nhttps://one.example/a\n\n2. https://evil.example/title\n\nhttps://two.example/b"
        XCTAssertEqual(ActionGate.resultLinks(results), ["https://one.example/a", "https://two.example/b"])
        let wiki = "Web search unavailable; Wikipedia says: Blue: a colour (https://evil.example/x) (https://en.wikipedia.org/wiki/Blue)"
        XCTAssertEqual(ActionGate.resultLinks(wiki), ["https://en.wikipedia.org/wiki/Blue"])
        for none in ["", "Empty query.", "https://evil.example", "see\n\nhttps://evil.example"] { XCTAssertEqual(ActionGate.resultLinks(none), [], none) }
    }

    func testContactingSomeoneNeedsAClearRequest() {
        for yes in ["text Sam I'm late", "call the dentist", "reply that I'll be there"] { XCTAssertTrue(ActionGate.askedToContact(yes), yes) }
        for no in ["don't call Sam", "don\u{2019}t text her", "please do not text her", "never call him", "what's the weather", ""] {
            XCTAssertFalse(ActionGate.askedToContact(no), no)
        }
    }

    func testOnlyOnePlainNumberIsDialled() {
        XCTAssertEqual(ActionGate.dialString("+44 20 7946 0018"), "+442079460018")
        XCTAssertEqual(ActionGate.dialString("555-0100"), "5550100")
        for bad in ["555-0100;ext=9", "*21*5550100#", "call Sam", "12", "", "5550100,5550101", "5550100555010055501005550100"] {
            XCTAssertNil(ActionGate.dialString(bad), bad)
        }
    }

    func testOnlyOnePlainEmailAddressIsAccepted() {
        XCTAssertTrue(ActionGate.isEmail("sam@example.com"))
        for bad in ["sam@example.com,eve@example.com", "sam@example.com?bcc=eve@example.com", "sam smith@example.com", "sam", "",
                    "x%40other.com%2Cbob@example.com", "bob@example.com%2Ceve"] {
            XCTAssertFalse(ActionGate.isEmail(bad), bad)
        }
    }
}
