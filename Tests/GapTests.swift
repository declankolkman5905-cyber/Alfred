import XCTest
@testable import Jarvis

/// Agent files that can't be read in full, and small gaps in what Alfred says and logs.
final class GapTests: XCTestCase {
    func testAnAgentHeaderThatCannotBeReadInFullAllowsNothing() {
        for text in ["---\nname: A\ntools: web_search\nDo it.", "---\nname: A\ntool: web_search\n---\nDo it.",
                     "---\nname: A\ntools = web_search\n---\nDo it.", "---\nname: A\ntools: web_search\n- send_message\n---\nDo it.",
                     "---\ntools: web_search\nDo it.\n---\nMore.", "—-\ntools: web_search\n—-\nDo it.",
                     "name: A\ntools: web_search\n---\nDo it.", "--- \ntool: web_search",
                     // A header that does not start the file, or isn't written with dashes and colons.
                     "# My agent\n---\ntools: web_search\n---\nDo.", "My agent\n---\nname: A\ntools: web_search\n---\nDo.",
                     "description: helps\ntools: web_search\n---\nDo.", "tools = web_search\n---\nDo.", "```yaml\ntools: web_search\n```\nDo.",
                     "+++\ntool = \"web_search\"\n+++\nDo.", "***\n**Tools:** web_search\n***\nDo.",
                     // Entries that contradict each other.
                     "---\ntools: web_search\ntools: all\n---\nDo.", "---\ntools: all, except forget\n---\nDo.", "---\ntools: web_search, all\n---\nDo.",
                     // UTF-16 without its marker.
                     "---\ntools: web_search\n---\nDo.".map { "\($0)\0" }.joined()] {
            let def = CustomAgents.parse(text, fallback: "F")
            XCTAssertEqual(def.tools, [], text)
            XCTAssertTrue(def.instructions.contains("couldn't read"), text)
        }
        // Still found by its own name, so the owner can be told.
        XCTAssertEqual(CustomAgents.parse("---\nname: A\ntool: web_search\n---\n", fallback: "F").name, "A")
    }

    func testAReadableAgentFileKeepsWhatItAllows() {
        for text in ["Just be helpful.", "Do it.\n---\nMore.", "---\nname: A\nmax_steps: 3\n---\nDo it.", "---\n---\nDo it."] {
            XCTAssertNil(CustomAgents.parse(text, fallback: "F").tools, text)
        }
        let def = CustomAgents.parse("\u{FEFF}\n---\r\n# mine\r\nName: A\r\ntools:\r\n  - web_search\r\n\r\nmax_steps: 3\r\n---\r\nDo it.\r\n---\r\nMore.", fallback: "F")
        XCTAssertEqual(def.tools, ["web_search"])
        XCTAssertEqual(def.name, "A")
        XCTAssertEqual(def.maxSteps, 3)
        XCTAssertEqual(def.instructions, "Do it.\n---\nMore.")
        for text in [CustomAgents.researcher, CustomAgents.planner] {
            XCTAssertNotNil(CustomAgents.parse(text, fallback: "F").tools, text)
        }
    }

    func testAnInvisibleCharacterDoesNotHideAnAgentHeader() {
        for mark in ["\0", "\u{AD}", "\u{200C}", "\u{200E}", "\u{2060}"] {
            XCTAssertEqual(CustomAgents.parse("\(mark)---\ntools: web_search\n---\nDo.", fallback: "F").tools, ["web_search"], mark.debugDescription)
        }
        XCTAssertNil(CustomAgents.parse("Tools are there to be used.\nDo it.", fallback: "F").tools)
    }

    func testAnAgentFileThatIsNotUTF8AllowsNothing() throws {
        let file = CustomAgents.folder.appendingPathComponent("GapTestEncoding.md")
        defer { try? FileManager.default.removeItem(at: file) }
        for encoding in [String.Encoding.utf16, .windowsCP1252] {
            try "---\nname: Narrow\ntools: web_search\n---\nCaf\u{E9} finder.".write(to: file, atomically: true, encoding: encoding)
            let def = CustomAgents.definition("GapTestEncoding")
            XCTAssertEqual(def?.tools, [], "\(encoding)")
            XCTAssertEqual(def?.unreadable, true, "\(encoding)")
        }
    }

    @MainActor func testAHomeThatCannotBeSavedIsNotCalledSet() {
        let s = Settings.shared, was = (s.homeLat, s.homeLon, s.hasHomeLocation), status = ArrivalBriefManager.shared.status
        defer { s.hasHomeLocation = was.2; ArrivalBriefManager.shared.status = status }
        s.hasHomeLocation = false
        let out = ArrivalBriefManager.shared.keepHome(1, 2, save: { _, _ in false })
        XCTAssertTrue(out.contains("could not save"), out)
        XCTAssertFalse(s.hasHomeLocation)
        XCTAssertEqual(s.homeLat, was.0)
        XCTAssertEqual(s.homeLon, was.1)
    }

    /// The first sentence and the voice settings must not wait on the main thread for iOS to list its voices.
    @MainActor func testTheVoicesAreNeverListedOnTheMainThread() async {
        defer { VoiceEngine.listVoices = VoiceEngine.realVoices }
        let butler = VoiceInfo(id: "gap", name: "Arthur", language: "en-GB", quality: .premium, isNovelty: false, isPersonal: false, gender: .male)
        VoiceEngine.listVoices = { Thread.isMainThread ? [] : [butler] }
        var got: [VoiceInfo]?
        VoiceEngine.loadVoices { got = $0 }
        XCTAssertNil(got, "it doesn't wait")
        for _ in 0..<500 where got == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(got?.map(\.id), ["gap"])
    }

    /// Looking one voice up can take iOS as long. He still speaks, in the usual voice if need be.
    @MainActor func testASlowVoiceHoldsNothingUp() async {
        let voice = VoiceEngine(), s = Settings.shared, was = (s.voiceEngine, s.voiceID)
        defer { VoiceEngine.findVoice = VoiceEngine.realVoice; (s.voiceEngine, s.voiceID) = was; voice.hush() }
        (s.voiceEngine, s.voiceID) = ("system", "gap-voice")
        var askedOnMain: Bool?
        VoiceEngine.findVoice = { w in
            guard w.ids.first == "gap-voice" else { return nil }
            let main = Thread.isMainThread
            DispatchQueue.main.async { askedOnMain = main }
            if !main { Thread.sleep(forTimeInterval: 1) }
            return nil
        }
        let from = Date()
        voice.speak("Good evening.")
        XCTAssertLessThan(Date().timeIntervalSince(from), 0.9)
        for _ in 0..<500 where askedOnMain == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(askedOnMain, false)
    }

    /// iOS can take its time over a cancel, and the screen must not stand still for it.
    @MainActor func testANotificationIsNeverCancelledOnTheMainThread() async {
        defer { Notify.remove = Notify.realRemove }
        var seen: [String] = []
        Notify.remove = { id, shownToo in
            let main = Thread.isMainThread
            DispatchQueue.main.async { seen.append((main ? "main " : "") + id + (shownToo ? "+" : "")) }
        }
        Notify.cancel("gap-one")
        Notify.cancel("gap-two", shownToo: true)
        for _ in 0..<500 where seen.count < 2 { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(seen, ["gap-one", "gap-two+"])
    }

    @MainActor func testTheOwnerIsToldAnAgentFileCouldNotBeRead() async throws {
        let file = CustomAgents.folder.appendingPathComponent("GapTestBroken.md")
        try "---\ntool: web_search\n---\nDo it.".write(to: file, atomically: true, encoding: .utf8)
        // With the pilot up no sheet can appear, so a run that got as far as asking would not hang here.
        Assistant.shared.pilotOpen = true
        defer { Assistant.shared.pilotOpen = false; try? FileManager.default.removeItem(at: file) }
        let env = ToolEnv(userText: "run the GapTestBroken agent")
        let out = await Tools.run("run_agent", ["name": "GapTestBroken", "task": "x"], env: env)
        XCTAssertEqual(env.failureCode, "agent_unreadable", out)
        XCTAssertNotEqual(ActionLog.reason("agent_unreadable"), ActionLog.reason(ActionLog.unknown))
    }

    @MainActor func testTheScreenToolSaysWhyItCouldNotAsk() async {
        let mode = Settings.shared.screenMode
        Settings.shared.screenMode = "auto"
        defer { Settings.shared.screenMode = mode }
        for (busy, words) in [(true, "something else is open"), (false, "open Alfred")] {
            let env = ToolEnv(userText: "what is this")
            env.session.screenWaiting = true
            env.askedWhileBusy = busy
            let out = await Tools.run("look_at_screen", [:], env: env)
            XCTAssertTrue(out.contains(words), out)
        }
    }

    @MainActor func testAScreenQuestionThatFoundAlfredBusyMayBeAskedAgain() async throws {
        let s = Settings.shared, was = (s.approvalMode, s.screenMode)
        (s.approvalMode, s.screenMode) = ("always", "auto")
        // Busy when first asked; free by the time the model calls look_at_screen.
        Assistant.shared.pilotOpen = true
        defer { (s.approvalMode, s.screenMode) = was; Assistant.shared.pilotOpen = false }
        var seen: [String] = []
        let run = Task { @MainActor in
            try await Agent.run("what's on my screen", useHistory: false, session: ToolSession(), model: { c in
                await MainActor.run {
                    seen.append(c.system)
                    Assistant.shared.pilotOpen = false
                    return seen.count == 1 ? LLMReply(text: "", calls: [ToolCall(id: "1", name: "look_at_screen", args: [:])])
                        : LLMReply(text: "Very good.", calls: [])
                }
            })
        }
        var asked = false
        for _ in 0..<500 where !asked && seen.count < 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
            if Assistant.shared.consentPrompt != nil { asked = true; Assistant.shared.cancelCurrent(keepWaiting: true) } // a "no"
        }
        _ = try await run.value
        XCTAssertTrue(asked, "no second question")
        XCTAssertTrue(seen.first?.contains("something else is open") == true)
    }

    func testAnAnswerThatIsNotWholeNeverPassesAsFinished() async throws {
        for reason in ["MAX_TOKENS", "length", "max_tokens"] { XCTAssertEqual(LLM.ending(reason), .cutOff, reason) }
        for reason in ["refusal", "SAFETY", "content_filter", "PROHIBITED_CONTENT"] { XCTAssertEqual(LLM.ending(reason), .declined, reason) }
        for reason in ["STOP", "stop", "end_turn", "tool_use", "tool_calls"] { XCTAssertNil(LLM.ending(reason), reason) }
        XCTAssertNil(LLM.ending(nil))
        let timer = ToolCall(id: "1", name: "set_timer", args: [:])
        XCTAssertNil(try? LLM.usable(LLMReply(text: "Half", calls: [], ending: .declined)))
        XCTAssertNil(try? LLM.usable(LLMReply(text: "On it", calls: [timer], ending: .cutOff)), "half an action must not run")
        XCTAssertEqual(try LLM.usable(LLMReply(text: "", calls: [timer])).calls.count, 1)
        let out = try await Agent.run("tell me a story", useHistory: false, session: ToolSession(), model: { _ in LLMReply(text: "Once upon", calls: [], ending: .cutOff) })
        XCTAssertTrue(out.text.hasPrefix("Once upon") && out.text.contains("as far as I got"), out.text)
    }

    func testAnAgentWithoutTheScreenToolIsNotToldToCallIt() async {
        func prompt(_ mayLook: Bool) async -> String {
            await Agent.systemPrompt("hi", imageNote: "", extra: "", includePrivateContext: false, session: ToolSession(), mayLook: mayLook)
        }
        let with = await prompt(true), without = await prompt(false)
        XCTAssertTrue(with.contains("look_at_screen"))
        XCTAssertFalse(without.contains("look_at_screen"))
    }

    @MainActor func testThePhaseDoesNotStayAtExecutingAfterAnAction() async {
        let mode = Settings.shared.approvalMode, phase = Assistant.shared.phase
        Settings.shared.approvalMode = "smart" // the owner's own request: no sheet
        defer { Settings.shared.approvalMode = mode; Assistant.shared.phase = phase }
        Assistant.shared.phase = .thinking
        _ = await Tools.run("flashlight", ["on": false], env: ToolEnv(userText: "turn off the flashlight"))
        XCTAssertEqual(Assistant.shared.phase, .thinking)
    }

    @MainActor func testAnOpenPilotHasItsOwnLogReason() async {
        Assistant.shared.pilotOpen = true
        defer { Assistant.shared.pilotOpen = false }
        let env = ToolEnv(userText: "start the pilot")
        _ = await Tools.run("start_pilot", ["goal": "x"], env: env)
        XCTAssertEqual(env.failureCode, "pilot_open")
        XCTAssertNotEqual(ActionLog.reason("pilot_open"), ActionLog.reason(ActionLog.unknown))
    }

    func testAChessRunThatReadNoBoardSaysSo() async {
        let found = await ChessFlow.find(moves: 5, authorize: { true }, grab: { ScreenGrab.Grab() })
        XCTAssertEqual(found?.boardRead, false)
        XCTAssertNotEqual(ActionLog.reason("board_not_read"), ActionLog.reason(ActionLog.unknown))
    }

    func testAnUnnamedShortcutSaysWhatIsNeeded() async {
        let out = await Tools.run("run_shortcut", ["name": "Gap Test Shortcut"], env: ToolEnv(userText: "hello"))
        XCTAssertTrue(out.contains("as in 'run Gap Test Shortcut'"), out)
        let short = await Tools.run("run_shortcut", ["name": "TV"], env: ToolEnv(userText: "run TV"))
        XCTAssertTrue(short.contains("added as a helper in Settings"), short)
    }
}
