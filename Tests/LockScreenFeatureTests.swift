import XCTest
@testable import Jarvis

/// The Lock Screen tiles, controls and links: where each one goes, and what waits for an unlocked iPhone.
@MainActor final class LockScreenFeatureTests: XCTestCase {
    private let a = Assistant.shared

    private func until(_ what: String, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("timed out: \(what)")
        return false
    }

    func testEveryFeatureHasItsOwnLink() {
        for feature in AlfredLink.allCases {
            XCTAssertEqual(AlfredLink.parse(feature.url), feature, feature.rawValue)
            XCTAssertEqual(AlfredLink.parse(URL(string: "ALFRED://open/\(feature.rawValue)")!), feature)
            XCTAssertEqual(AlfredLink.parse(URL(string: "alfred://feature/\(feature.rawValue)/")!), feature)
        }
    }

    func testBadOrForeignLinksOpenNothing() {
        for bad in ["https://pilot", "alfred://", "alfred://listen", "alfred://listen/", "alfred://pilot?x=1",
                    "alfred://pilot/more", "alfred://unknown", "alfred:open", "alfred://open/unknown"] {
            XCTAssertNil(AlfredLink.parse(URL(string: bad)!), bad)
        }
    }

    func testThePilotTileAsksForThePilotSheet() async throws {
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "the app must be on the screen")
        let old = a.pilotRequest
        defer { a.pilotRequest = old }
        a.pilotRequest = nil
        SharedScreen.$assumed.withValue(.never) { a.openPilotFromLockScreen() }
        await until("pilot asked") { a.pilotRequest != nil }
        XCTAssertEqual(a.pilotRequest?.goal, "Guide me on this screen.")
        XCTAssertTrue(a.pilotRequest?.sharesFirst ?? false, "sharing is off, so iOS's sheet is opened first")
    }

    func testThePilotTileDoesNotStackASecondSheet() async throws {
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "the app must be on the screen")
        let old = a.pilotRequest
        defer { a.pilotRequest = old }
        a.pilotRequest = nil
        a.pilotOpen = true
        defer { a.pilotOpen = false }
        a.openPilotFromLockScreen()
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertNil(a.pilotRequest)
    }

    func testPagesWithPrivateDataWaitForTheUnlockedIPhone() {
        let saved = a.log, open = a.otherSheetOpen, sheet = FeatureRouter.shared.sheet
        defer { a.log = saved; a.otherSheetOpen = open; FeatureRouter.shared.sheet = sheet }
        FeatureRouter.shared.sheet = nil
        a.log = []
        DeviceLock.$assumed.withValue(true) {
            FeatureRouter.shared.open(URL(string: "alfred://settings")!)
        }
        XCTAssertNil(FeatureRouter.shared.sheet)
        XCTAssertFalse(a.otherSheetOpen)
        XCTAssertEqual(a.log.last?.text, DeviceLock.line)
    }

    func testAPageLinkOpensItsSheetWhenUnlocked() {
        let open = a.otherSheetOpen, sheet = FeatureRouter.shared.sheet
        defer { a.otherSheetOpen = open; FeatureRouter.shared.sheet = sheet; a.otherSheetOpen = open }
        a.otherSheetOpen = false
        DeviceLock.$assumed.withValue(false) {
            FeatureRouter.shared.open(URL(string: "alfred://memory")!)
        }
        XCTAssertEqual(FeatureRouter.shared.sheet, .memory)
        XCTAssertTrue(a.otherSheetOpen, "no question is shown over the page")
    }

    func testTheBriefingControlWaitsForTheUnlockedApp() async throws {
        let active = await a.waitUntilActive()
        try XCTSkipUnless(active, "the app must be on the screen")
        let day = UserDefaults.standard.string(forKey: "lastBriefing"), saved = a.log
        UserDefaults.standard.removeObject(forKey: "lastBriefing")
        a.log = []
        defer { a.log = saved; UserDefaults.standard.set(day, forKey: "lastBriefing"); a.cancelCurrent() }
        DeviceLock.$assumed.withValue(true) {
            a.deliverLockScreenBriefing()
        }
        await until("the briefing says why it waits") { a.log.contains { $0.text == DeviceLock.line } }
        XCTAssertNil(UserDefaults.standard.string(forKey: "lastBriefing"), "still to come when the iPhone is unlocked")
    }
}
