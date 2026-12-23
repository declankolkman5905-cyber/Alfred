import CoreGraphics
import CryptoKit
import XCTest
@testable import Jarvis

/// The tapping helper: who may ask, what he never taps, and that every doubt leaves the tap to the owner.
final class HandTests: XCTestCase {
    private let key = SymmetricKey(data: [UInt8](repeating: 7, count: 32))
    private let hex = String(repeating: "07", count: 32)

    // MARK: messages

    func testOnlyAWholeKeyCounts() {
        XCTAssertNotNil(HandSignal.key(hex))
        for wrong in [nil, "", "07", String(hex.dropLast()), hex + "0", String(repeating: "+7", count: 32), String(repeating: "zz", count: 32)] {
            XCTAssertNil(HandSignal.key(wrong), wrong ?? "none")
        }
    }

    func testAChangedForeignOrTurnedAroundMessageIsRefused() throws {
        let ask = HandSignal.Ask(kind: .tap, apps: ["a"], x: 0.5, y: 0.5, says: "Tap Play")
        let message = try HandSignal.seal(ask, part: "ask", key: key)
        XCTAssertEqual(HandSignal.open(HandSignal.Ask.self, from: message, part: "ask", key: key), ask)
        var changed = message
        changed[changed.count - 3] ^= 1
        XCTAssertNil(HandSignal.open(HandSignal.Ask.self, from: changed, part: "ask", key: key))
        XCTAssertNil(HandSignal.open(HandSignal.Ask.self, from: message, part: "ask", key: SymmetricKey(size: .bits256)))
        XCTAssertNil(HandSignal.open(HandSignal.Ask.self, from: message, part: "answer|" + ask.id, key: key))
        XCTAssertNil(HandSignal.open(HandSignal.Ask.self, from: Data(count: 32), part: "ask", key: key))
        XCTAssertNil(HandSignal.open(HandSignal.Ask.self, from: Data(count: HandSignal.longest + 1), part: "ask", key: key))
    }

    func testAnAskCountsOnceAndOnlyWhileItIsFresh() {
        var once = HandSignal.Once()
        let ask = HandSignal.Ask(kind: .tap, time: 1000)
        XCTAssertTrue(once.admits(ask, now: 1001))
        XCTAssertFalse(once.admits(ask, now: 1002))
        XCTAssertFalse(once.admits(ask, now: 1000 + 3 * HandSignal.lifetime))
        XCTAssertFalse(once.admits(HandSignal.Ask(kind: .tap, time: 900), now: 1001))
        XCTAssertFalse(once.admits(HandSignal.Ask(kind: .tap, time: 1100), now: 1001))
    }

    // MARK: what lies under the finger

    private func refusal(_ things: [HandRules.Thing], says: String = "Tap it", drawn: Bool = false) -> HandRules.Refusal? {
        HandRules.refusal(says: says, things: things, drawn: drawn)
    }

    func testHeTapsAnOrdinaryNamedButton() {
        XCTAssertNil(refusal([.init(kind: .other), .init(kind: .button, label: "Play"), .init(kind: .text, label: "Play")], says: "Tap Play"))
        XCTAssertNil(refusal([.init(kind: .field, label: "Search")], says: "Tap the search field"))
        XCTAssertNil(refusal([.init(kind: .button, label: "Replay")], says: "Tap Replay"))
    }

    func testDangerInHisWordsTheNameOrTheIdentifierIsLeftToTheOwner() {
        for label in ["Send", "Delete", "Buy now", "Pay $5", "Place Order", "Subscribe", "Log Out", "Sign in", "Confirm", "Resign", "Get Premium",
                      "Löschen, delete", "Install", "Allow", "ＤＥＬＥＴＥ", "D\u{0435}lete", "Reply", "Remove from library"] {
            XCTAssertEqual(refusal([.init(kind: .button, label: label)]), .danger, label)
            XCTAssertEqual(refusal([.init(kind: .button, label: "OK")], says: label), .danger, label)
        }
        XCTAssertEqual(refusal([.init(kind: .button, label: "Next", identifier: "sendButton")]), .danger)
        XCTAssertEqual(refusal([.init(kind: .other, label: "Checkout"), .init(kind: .button, label: "Next")]), .danger)
    }

    func testHeNeverTypesAndNeverTouchesAnAlert() {
        XCTAssertEqual(refusal([.init(kind: .key, label: "a")]), .typing)
        XCTAssertEqual(refusal([.init(kind: .secure, label: "Next")]), .typing)
        XCTAssertEqual(refusal([.init(kind: .alert, label: "Hello"), .init(kind: .button, label: "OK")]), .covered)
    }

    func testWhatHasNoNameIsLeftToTheOwnerExceptOnADrawnBoard() {
        XCTAssertEqual(refusal([]), .unknown)
        XCTAssertEqual(refusal([.init(kind: .other)]), .unknown)
        XCTAssertEqual(refusal([.init(kind: .other, label: "Start page", identifier: "Content"), .init(kind: .other)]), .unknown)
        XCTAssertEqual(refusal([.init(kind: .other, identifier: "Content")]), .unknown)
        XCTAssertNil(refusal([.init(kind: .other), .init(kind: .other, label: "Liked Songs")]))
        XCTAssertNil(refusal([.init(kind: .other)], drawn: true))
        XCTAssertEqual(refusal([.init(kind: .other, label: "Toolbar"), .init(kind: .button)], drawn: true), .unknown)
        XCTAssertEqual(refusal([.init(kind: .button, label: " … ")]), .unknown)
    }

    func testNoAppForMoneyMessagesOrSettingsIsOffered() {
        for app in HandApp.all {
            for word in ["bank", "wallet", "passbook", "preferences", "mobilesms", "mail", "appstore", "passwords", "shortcuts", "myjarvis"] {
                XCTAssertFalse(app.id.lowercased().contains(word), app.id)
            }
        }
        XCTAssertEqual(Set(HandApp.all.map(\.id)).count, HandApp.all.count)
    }

    // MARK: Alfred's side

    @MainActor func testOneMissingConditionIsEnoughToLeaveTheTapToTheOwner() {
        func obstacle(on: Bool = true, apps: [String] = ["a"], key: Bool = true, locked: Bool = false, sharing: Bool = true,
                      inFront: Bool = false, english: Bool = true) -> HandLink.Outcome? {
            HandLink.obstacle(on: on, apps: apps, hasKey: key, locked: locked, sharing: sharing, inFront: inFront, english: english)
        }
        XCTAssertNil(obstacle())
        XCTAssertNotNil(obstacle(on: false))
        XCTAssertNotNil(obstacle(apps: []))
        XCTAssertNotNil(obstacle(key: false))
        XCTAssertNotNil(obstacle(locked: true))
        XCTAssertNotNil(obstacle(sharing: false))
        XCTAssertNotNil(obstacle(inFront: true))
        XCTAssertNotNil(obstacle(english: false))
    }

    @MainActor func testTheSwitchAndEveryAppAreOffAtFirst() {
        let d = UserDefaults.standard
        XCTAssertFalse(d.object(forKey: "handTaps") as? Bool ?? false)
        XCTAssertEqual(d.stringArray(forKey: "handApps") ?? [], [])
    }

    @MainActor func testNothingIsAskedOfTheHelperWhileTheSwitchIsOff() async {
        let link = HandLink()
        var asked = false
        link.send = { ask, _ in asked = true; return HandSignal.Answer(id: ask.id, tapped: true) }
        let outcome = await link.tap(CGPoint(x: 0.5, y: 0.5), says: "Tap Play", asked: false, isStopped: { false })
        XCTAssertEqual(outcome, .yours(line: nil))
        XCTAssertFalse(asked)
    }

    // MARK: the spot must still look the same

    private func picture(_ paint: (CGContext) -> Void) -> CGImage {
        let c = CGContext(data: nil, width: 400, height: 800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 400, height: 800))
        c.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        paint(c)
        return c.makeImage()!
    }

    func testAChangedSpotIsNoticedAndAChangeElsewhereIsNot() {
        let button = picture { $0.fill(CGRect(x: 190, y: 390, width: 20, height: 20)) }
        let middle = CGPoint(x: 0.5, y: 0.5)
        XCTAssertTrue(HandSight.same(button, button, around: middle))
        XCTAssertTrue(HandSight.same(button, picture { $0.fill(CGRect(x: 190, y: 390, width: 20, height: 20)); $0.fill(CGRect(x: 0, y: 0, width: 80, height: 80)) }, around: middle))
        XCTAssertFalse(HandSight.same(button, picture { _ in }, around: middle))
        XCTAssertFalse(HandSight.same(button, picture { $0.fill(CGRect(x: 180, y: 380, width: 20, height: 20)) }, around: middle))
    }

    func testTheModelHearsOfTheTapsOnlyWhenHeMayTap() {
        XCTAssertTrue(PilotController.prompt(goal: "x", history: [], taps: true).contains("tapped for the owner"))
        XCTAssertFalse(PilotController.prompt(goal: "x", history: []).contains("tapped for the owner"))
    }
}
