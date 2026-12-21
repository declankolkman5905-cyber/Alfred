import XCTest
@testable import Jarvis

/// The approval policy as tables: tool, what the turn has seen, what must happen.
final class ConsentPolicyTests: XCTestCase {
    private let reads = ["list_events", "list_reminders", "find_contact", "get_location", "get_weather", "search_memory",
                         "device_status", "agent_file"]
    private let reversible = ["set_timer", "set_alarm", "create_reminder", "create_event", "set_brightness", "flashlight",
                              "copy_to_clipboard", "save_note", "remember", "directions", "play_music", "open_app", "deep_research"]
    private let contact = ["send_message", "send_email", "call"]
    private let careful = ["forget", "run_shortcut", "open_url", "run_agent", "start_pilot"]
    private let web = ["web_search", "get_news", "read_webpage"]

    private func expect(_ tools: [String], _ facts: OriginFacts, _ expected: ConsentDecision, mode: String = "smart", line: UInt = #line) {
        for t in tools { XCTAssertEqual(ConsentPolicy.decide(t, facts, mode: mode), expected, "\(t), mode \(mode), \(facts)", line: line) }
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
        for bad in ["sam@example.com,eve@example.com", "sam@example.com?bcc=eve@example.com", "sam smith@example.com", "sam", ""] {
            XCTAssertFalse(ActionGate.isEmail(bad), bad)
        }
    }
}
