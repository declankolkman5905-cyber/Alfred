import XCTest
import UltronKit
@testable import Jarvis

/// The first-start guide: who sees it, what the start asks for meanwhile, and how it ends.
@MainActor final class FirstStartTests: XCTestCase {
    private final class Phone {
        var hearing = PermissionAccess.State.notAsked, notices = PermissionAccess.State.notAsked
        var asked: [String] = []
        var access: PermissionAccess {
            PermissionAccess(hearing: { self.hearing }, askHearing: { done in self.asked.append("hearing"); done(self.hearing == .granted) },
                             notices: { self.notices }, askNotices: { self.asked.append("notices") })
        }
    }

    private func defaults() -> UserDefaults {
        let name = "first-start-" + UUID().uuidString
        return UserDefaults(suiteName: name)!
    }
    private func settle() async { try? await Task.sleep(nanoseconds: 300_000_000) }

    func testANewInstallGetsTheGuideAndTheStartAsksNothing() async {
        let phone = Phone()
        FirstStart.shared.access = phone.access
        Assistant.shared.boot()
        await settle()
        XCTAssertEqual(FirstStart.shared.page, 0)
        XCTAssertTrue(FirstStart.shared.waiting)
        XCTAssertEqual(phone.asked, [])
        Assistant.shared.phase = .sleeping   // whatever another test left
        Assistant.shared.listenNow()   // Siri or the Action button meanwhile
        XCTAssertEqual(phone.asked, [])
        XCTAssertTrue(Assistant.shared.phase == .sleeping)
    }

    /// The same two halves without the one start of the process, so they also run inside the app.
    func testOldDataMeansNoGuideAndTheStartAsksBoth() async {
        let d = defaults()
        d.set("sir", forKey: "callMe")
        let first = FirstStart(defaults: d, readable: true)
        XCTAssertNil(first.page)
        XCTAssertFalse(first.waiting)
        let phone = Phone()
        Assistant.shared.startUp(asking: true, access: phone.access)
        await settle()
        XCTAssertEqual(phone.asked.sorted(), ["hearing", "notices"])
    }

    func testAnOldInstallSeesNoGuideAndIsAskedAsBefore() async throws {
        try XCTSkipIf(Assistant.shared.booted, "The app around this test has started already; run_app_tests.sh gives it a process of its own.")
        UserDefaults.standard.set("sir", forKey: "callMe")
        defer { UserDefaults.standard.removeObject(forKey: "callMe") }
        let phone = Phone()
        FirstStart.shared.access = phone.access
        Assistant.shared.boot()
        await settle()
        XCTAssertNil(FirstStart.shared.page)
        XCTAssertEqual(phone.asked.sorted(), ["hearing", "notices"])
    }

    func testAKeyMemoriesHistoryOrASettingEachMeanAnOldInstall() {
        let d = defaults()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("first-start-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertFalse(FirstStart.hasOldData(d, folder: folder) { _ in false })
        XCTAssertTrue(FirstStart.hasOldData(d, folder: folder) { $0 == "key.anthropic" })
        XCTAssertTrue(FirstStart.hasOldData(d, folder: folder) { $0 == "key.elevenlabs" })
        for file in ["memory.json", "history.json", "Jarvis Notes.md", "Agents"] {
            let url = folder.appendingPathComponent(file)
            try? Data().write(to: url)
            XCTAssertTrue(FirstStart.hasOldData(d, folder: folder) { _ in false }, file)
            try? FileManager.default.removeItem(at: url)
        }
        d.set(false, forKey: "followUp")
        XCTAssertTrue(FirstStart.hasOldData(d, folder: folder) { _ in false })
    }

    func testAnInterruptedGuideGoesOnAtTheSamePageEvenAfterSettingsChanged() {
        let d = defaults()
        let first = FirstStart(defaults: d, readable: true, isOld: { false })
        first.next(); first.next(); first.back(); first.next()
        let again = FirstStart(defaults: d, readable: true, isOld: { true })
        XCTAssertEqual(again.page, 2)
        XCTAssertTrue(again.waiting)
        d.set(99, forKey: FirstStart.pageKey)
        XCTAssertEqual(FirstStart(defaults: d, readable: true, isOld: { false }).page, 0)
    }

    func testALockedIPhoneDecidesNothing() {
        let d = defaults()
        let locked = FirstStart(defaults: d, readable: false, isOld: { false })
        XCTAssertNil(locked.page)
        XCTAssertNil(d.object(forKey: FirstStart.doneKey))
        XCTAssertTrue(FirstStart(defaults: d, readable: true, isOld: { false }).waiting)
    }

    func testLaterOnEveryPageEndsTheGuideForGoodAndAsksNothing() async {
        let phone = Phone()
        for page in 0..<FirstStart.pages {
            let d = defaults()
            let first = FirstStart(defaults: d, readable: true, isOld: { false })
            first.access = phone.access
            for _ in 0..<page { first.next() }
            XCTAssertEqual(first.page, page)
            first.close()
            XCTAssertNil(first.page)
            XCTAssertFalse(first.waiting)
            let again = FirstStart(defaults: d, readable: true, isOld: { false })
            XCTAssertNil(again.page)
            XCTAssertFalse(again.waiting)
        }
        await settle()
        XCTAssertEqual(phone.asked, [])
    }

    func testNextOnTheLastPageFinishesAndGrantedHearingStartsWithoutAsking() async {
        let phone = Phone()
        phone.hearing = .granted
        let first = FirstStart(defaults: defaults(), readable: true, isOld: { false })
        first.access = phone.access
        for _ in 0..<FirstStart.pages { first.next() }
        await settle()
        XCTAssertNil(first.page)
        XCTAssertTrue(Assistant.shared.micReady)
        XCTAssertEqual(phone.asked, [])
    }

    func testShowingItAgainDoesNotMakeTheStartWait() {
        let d = defaults()
        let first = FirstStart(defaults: d, readable: true, isOld: { true })
        XCTAssertNil(first.page)
        first.showAgain()
        first.next()
        let again = FirstStart(defaults: d, readable: true, isOld: { true })
        XCTAssertEqual(again.page, 1)
        XCTAssertFalse(again.waiting)
    }

    func testAPermissionIsReadEachTimeAndNeverCalledGrantedWhenItIsNot() async {
        let phone = Phone()
        let first = FirstStart(defaults: defaults(), readable: true, isOld: { false })
        first.access = phone.access
        phone.notices = .refused
        await first.askNotices()
        XCTAssertTrue(first.notices == .refused)
        XCTAssertTrue(first.hearing == .notAsked)
        XCTAssertFalse(first.examples.contains { $0.contains("timer") }, "a timer could not be heard")
        phone.notices = .granted; phone.hearing = .refused   // changed in iOS Settings
        await first.refresh { _ in false }
        XCTAssertTrue(first.notices == .granted)
        XCTAssertTrue(first.hearing == .refused)
        XCTAssertTrue(first.examples.contains { $0.contains("timer") })
    }

    func testAnEmptyOrClearlyWrongKeyIsNotSavedOverAGoodOne() {
        let first = FirstStart(defaults: defaults(), readable: true, isOld: { false })
        var stored: [String] = []
        let store: (String, String) -> Bool = { stored.append($0 + "=" + $1); return true }
        for wrong in ["", "   ", "hello", "https://aistudio.google.com/apikey", "my key is AIzaSyA1234567890abcdefghij", "sk-proj-abcdefghijklmnopqrstuvwx", "me@example-address-long.com"] {
            XCTAssertFalse(first.saveKey(wrong, store: store), wrong)
            XCTAssertTrue(first.keyNote.contains("changed nothing"), wrong)
        }
        XCTAssertEqual(stored, [])
        XCTAssertTrue(first.saveKey(" AIzaSyA1234567890abcdefghij_-k\n", store: store))
        XCTAssertEqual(stored.count, 1)
        XCTAssertTrue(first.keySaved)
        XCTAssertFalse(first.keyNote.contains("AIza"))
        XCTAssertFalse(first.saveKey("AIzaSyA1234567890abcdefghij", store: { _, _ in false }))
    }

    func testAFreeKeyGetsZeroPricesAndASmallLimitButNeverReplacesTheOwnersOwn() throws {
        var prices: [String: ModelPrice] = [:], limits: [MeterSettings] = []
        XCTAssertTrue(FirstStart.markGeminiFree(SpendSnapshot(), setPrice: { prices[$0] = $1 }, setLimits: { limits.append($0) }))
        XCTAssertEqual(prices.count, Provider.gemini.models.count)
        XCTAssertTrue(prices.allSatisfy { $0.key.hasPrefix("gemini:") && $0.value.inputMicrosPerMillion == 0 && $0.value.outputMicrosPerMillion == 0 })
        XCTAssertEqual(limits.map(\.capMicros), [10_000])

        var mine = SpendSnapshot()
        let owners = Spending.modelKey(.gemini, Provider.gemini.models[0])
        mine.prices[owners] = ModelPrice(inputMicrosPerMillion: 5, outputMicrosPerMillion: 7)
        mine.settings = limits[0]
        prices = [:]; limits = []
        XCTAssertTrue(FirstStart.markGeminiFree(mine, setPrice: { prices[$0] = $1 }, setLimits: { limits.append($0) }))
        XCTAssertNil(prices[owners])
        XCTAssertTrue(limits.isEmpty)

        var damaged = SpendSnapshot()
        damaged.problem = "damaged"
        prices = [:]
        XCTAssertFalse(FirstStart.markGeminiFree(damaged, setPrice: { prices[$0] = $1 }, setLimits: { limits.append($0) }))
        XCTAssertTrue(prices.isEmpty && limits.isEmpty)
    }

    /// Left the guide before its notifications page: the first timer or alarm asks, and none is called set if it can't ring.
    func testATimerOrAlarmAsksForNotificationsAndNeverClaimsOneThatCannotRing() async {
        let phone = Phone(), mode = Settings.shared.approvalMode, helpers = Settings.shared.helpers
        phone.notices = .refused
        Settings.shared.helpers = []   // an "Alarm" shortcut would be used instead
        Settings.shared.approvalMode = "smart"   // the owner's own request: no sheet
        FirstStart.shared.access = phone.access
        defer { Settings.shared.approvalMode = mode; Settings.shared.helpers = helpers; FirstStart.shared.access = .phone }
        let timer = await Tools.run("set_timer", ["minutes": 10], env: ToolEnv(userText: "set a timer for ten minutes"))
        let alarm = await Tools.run("set_alarm", ["time": "2099-01-01T07:00"], env: ToolEnv(userText: "set an alarm"))
        XCTAssertEqual(phone.asked, ["notices", "notices"])
        XCTAssertTrue(timer.contains("would not ring"), timer)
        XCTAssertTrue(alarm.contains("would not ring"), alarm)
        phone.notices = .granted
        let set = await Tools.run("set_timer", ["minutes": 10], env: ToolEnv(userText: "set a timer for ten minutes"))
        XCTAssertTrue(set.hasPrefix("Timer set"), set)
    }

    func testAProjectIdCopiedFromAIStudioIsNotSavedOverAKey() {
        let first = FirstStart(defaults: defaults(), readable: true, isOld: { false })
        var stored: [String] = []
        XCTAssertFalse(first.saveKey("gen-lang-client-0123456789") { stored.append($1); return true })
        XCTAssertEqual(stored, [])
    }

    func testNextAndLaterSaveAPastedKeyAndStayOnceSoItsNoteIsRead() {
        for later in [false, true] {
            let first = FirstStart(defaults: defaults(), readable: true, isOld: { false })
            var stored: [String] = []
            let store: (String, String) -> Bool = { stored.append($1); return true }
            first.next()
            XCTAssertTrue(first.leave(later: later, pasted: "AIzaSyA1234567890abcdefghij", store: store))
            XCTAssertEqual(stored.count, 1)
            XCTAssertEqual(first.page, 1)
            XCTAssertFalse(first.keyNote.isEmpty)
            XCTAssertFalse(first.leave(later: later, pasted: "", store: store))
            XCTAssertEqual(first.page, later ? nil : 2)
        }
    }

    func testWhatBecameOfAKeyIsSpokenEveryTime() {
        let first = FirstStart(defaults: defaults(), readable: true, isOld: { false })
        var spoken: [String] = []
        first.announce = { spoken.append($0) }
        _ = first.saveKey("hello")
        _ = first.saveKey("hello")
        XCTAssertEqual(spoken, [first.keyNote, first.keyNote])
    }
}
