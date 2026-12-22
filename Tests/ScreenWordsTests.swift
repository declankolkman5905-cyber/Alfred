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

    func testPlainQuestionsAboutWhatIsInFrontOfTheOwner() {
        for words in ["read the page", "translate the page", "summarize the page", "summarise the article",
                      "describe the picture", "what is in the picture", "describe this", "read me this", "read what's here",
                      "read it", "translate it to English", "tell me what this says", "tell me what this is",
                      "tell me about this", "explain what this means", "what app is this", "what is this app",
                      "what do I press here", "what do I tap here", "where do I tap", "should I click this",
                      "how do I fix this", "is this true", "is this a good deal", "is this a good price",
                      "should I buy this", "does this look right", "does this look good", "how much is this",
                      "how much does this cost", "who sent this", "who wrote this", "who posted this",
                      "what language is this", "what song is this", "what kind of plant is this", "what's this number",
                      "what's going on here", "what's the answer to this", "what's the answer here",
                      "which answer is right", "add this up", "fix the grammar in this", "what should I say to this",
                      "how should I reply", "save this recipe", "add this event to my calendar", "do you see this",
                      "can you see this", "see this", "what am I seeing", "what do you see", "who's that", "what's wrong with this",
                      "what does this say about the fee", "what does the error say", "explain the error message",
                      "explain the chart on this slide"] {
            XCTAssertTrue(ActionGate.mentionsScreen(words), words)
        }
    }

    func testCommandsAndGeneralQuestionsDoNotNeedTheScreen() {
        for words in ["send this message to Anna: running late", "send this email to Bob saying I'm late", "send that email",
                      "did that email send", "remind me to pay this bill", "remind me to reply to that email",
                      "remind me to send that letter", "remind me to post that letter", "add pay that bill to my list",
                      "take this photo", "translate this sentence into French: where is the station",
                      "what's on this page of my notes", "check this and that", "which one is bigger, Mars or Venus",
                      "which one is healthier, butter or margarine", "which one do you prefer", "which one is it",
                      "which of those should I do first", "who is that actor in Titanic", "who is that guy from Friends",
                      "who are those people in ABBA", "who is this week's guest on SNL", "who's that singing",
                      "what is the graph of x squared", "what's the error in my thinking", "explain the button battery warning",
                      "is this safe to eat raw: eggs", "what does this mean for tomorrow's plan", "explain that",
                      "what does that mean", "what do you think about that", "who is she", "who is he"] {
            XCTAssertFalse(ActionGate.mentionsScreen(words), words)
        }
    }

    func testDoingSomethingToTheScreenIsNotLookingAtIt() {
        for words in ["set the screen to 50 percent", "set screen to half", "set my screen to full", "lower the screen",
                      "lower my screen a bit", "put the screen at full brightness", "make the screen really bright",
                      "make the screen very dim", "make the screen slightly brighter", "make the screen even brighter",
                      "make the screen a lot brighter", "make my screen as bright as possible", "the screen is way too bright",
                      "the screen's too bright", "increase the screen's brightness",
                      "turn the brightness down on my phone screen", "dim my phone screen", "turn my phone screen down",
                      "brighten up the screen", "how bright is my screen", "lock my phone screen", "start recording the screen",
                      "stop recording my screen", "set screen timeout to 5 minutes", "change my lock screen wallpaper",
                      "add Gmail to my home screen", "put Gmail on my home screen", "open screen mirroring",
                      "turn on screen rotation", "remind me to clean my screen", "where can I get my screen fixed",
                      "I cracked my screen, find a repair shop", "call the screen repair shop",
                      "how much is a new iPhone screen", "what's playing on the big screen tonight"] {
            XCTAssertFalse(ActionGate.mentionsScreen(words), words)
            XCTAssertFalse(ActionGate.namesScreen(words), words)
        }
    }

    func testOnlyNamingTheScreenReachesForAnOlderScreenshot() {
        for words in ["what's on my screen", "look at my screen", "what's in my last screenshot", "read the screen shot",
                      "what does it say on screen", "what's on my lock screen", "what's on my phone screen", "what does my screen say",
                      "can you see my screen", "my screen shows an error, help", "explain this screen"] {
            XCTAssertTrue(ActionGate.namesScreen(words), words)
        }
        for words in ["what is this", "translate this", "read it out", "turn down the screen brightness", "dim the screen",
                      "brightness of my screen up", "how much screen time did I have today", "start a screen recording"] {
            XCTAssertFalse(ActionGate.namesScreen(words), words)
        }
    }

    func testAnAgentWithoutAToolsLineOrWithAllKeepsEveryTool() {
        for header in ["name: A\nmax_steps: 3", "tools: all", "tools: All", "tools:\n- all"] {
            XCTAssertNil(ActionGate.agentTools(header), header)
        }
    }

    func testAllAmongOtherEntriesIsNotEveryTool() {
        for header in ["tools: web_search, All", "tools: all, except forget", "tools:\n- all\n- web_search"] {
            XCTAssertNotNil(ActionGate.agentTools(header), header)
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
