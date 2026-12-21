import XCTest
@testable import Jarvis

/// When words are about the screen, and what an agent file's tools line allows.
final class ScreenWordsTests: XCTestCase {
    func testWordsAboutSomethingOnTheScreen() {
        for words in ["what's on my screen", "look at my screen", "what does this say", "what is this", "what's this",
                      "translate this", "explain this", "summarise this page", "summarize this article", "read it out",
                      "read this to me", "what am I looking at", "reply to this", "who is that", "which one should I pick",
                      "explain the chart", "what's in my last screenshot", "is this email a scam", "what does that button do",
                      "What’s this?", "what does this error mean", "translate that into German", "reply to that saying I'm busy",
                      "can you summarise this for me", "which of these is cheaper", "is this legit", "look at this"] {
            XCTAssertTrue(ActionGate.mentionsScreen(words), words)
        }
    }

    func testEverydayRequestsAreNotAboutTheScreen() {
        for words in ["turn down the screen brightness", "make the screen brighter", "dim the screen", "the weather here",
                      "what's on my calendar this week", "how much screen time did I have today", "lock the screen",
                      "start a screen recording", "directions to the post office", "translate good morning into French",
                      "explain the French revolution", "summarise my day", "remind me about the dentist this Friday",
                      "set an alarm for this evening", "remember this: my car is a blue Volvo", "note this down, buy milk",
                      "take a photo", "reply to Anna that I'm late", "what is this weekend's weather",
                      "turn the screen down", "the screen is too bright", "set screen brightness to half",
                      "turn on the flashlight, it's dark in here", "check this afternoon's meetings", "take a screenshot",
                      "who is the president of France", "which one of my alarms goes first"] {
            XCTAssertFalse(ActionGate.mentionsScreen(words), words)
        }
    }

    func testOnlyNamingTheScreenReachesForAnOlderScreenshot() {
        for words in ["what's on my screen", "look at my screen", "what's in my last screenshot", "read the screen shot",
                      "what does it say on screen", "what's on my lock screen"] {
            XCTAssertTrue(ActionGate.namesScreen(words), words)
        }
        for words in ["what is this", "translate this", "read it out", "turn down the screen brightness", "dim the screen",
                      "brightness of my screen up", "how much screen time did I have today", "start a screen recording"] {
            XCTAssertFalse(ActionGate.namesScreen(words), words)
        }
    }

    func testAnAgentWithoutAToolsLineOrWithAllKeepsEveryTool() {
        for header in ["name: A\nmax_steps: 3", "tools: all", "tools: web_search, All", "tools:\n- all"] {
            XCTAssertNil(ActionGate.agentTools(header), header)
        }
    }

    func testAToolsLineThatNamesNothingAllowsNothing() {
        for header in ["tools:", "name: A\ntools:   \nmax_steps: 3", "tools: []", "tools: ,", "tools:\n  web_search"] {
            XCTAssertEqual(ActionGate.agentTools(header), [], header)
        }
    }

    func testToolsAreReadFromALineOrAListBelow() {
        let both: Set<String> = ["web_search", "save_note"]
        for header in ["tools: web_search, save_note", "Tools: [web_search, \"save_note\"]", "tools:\n- web_search\n- save_note",
                       "name: A\r\ntools:\r\n  - web_search\r\n\r\n  # notes\r\n  - save_note\r\nmax_steps: 3"] {
            XCTAssertEqual(ActionGate.agentTools(header), both, header)
        }
        XCTAssertEqual(ActionGate.agentTools("tools: web_search\n- save_note"), ["web_search"])
    }
}
