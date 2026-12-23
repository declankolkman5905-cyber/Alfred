import XCTest
@testable import Jarvis

@MainActor
final class LockButlerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    func testStartReplaceEndKeep() {
        func move(_ wanted: Bool, _ age: TimeInterval?) -> LockButler.Move {
            LockButler.move(wanted: wanted, startedAt: age.map { now.addingTimeInterval(-$0) }, now: now)
        }
        XCTAssertEqual(move(true, nil), .start)
        XCTAssertEqual(move(false, nil), .keep)
        XCTAssertEqual(move(true, 3600), .keep)
        XCTAssertEqual(move(true, 6 * 3600 + 1), .replace)
        XCTAssertEqual(move(false, 3600), .end)
        XCTAssertEqual(move(false, 7 * 3600), .end)
    }

    func testThrottle() {
        func delay(_ new: ButlerDoing, ago: TimeInterval?) -> TimeInterval? {
            LockButler.delay(new, shown: .ready, lastSent: ago.map { now.addingTimeInterval(-$0) }, now: now)
        }
        XCTAssertNil(delay(.ready, ago: 9))
        XCTAssertEqual(delay(.thinking, ago: nil), 0)
        XCTAssertEqual(delay(.thinking, ago: 0.5), 0)
        XCTAssertEqual(delay(.thinking, ago: 9), 0)
        XCTAssertEqual(delay(.thinking, ago: 0.125), 0.375)
    }

    func testEveryPhaseHasAKind() {
        let kinds: [(Assistant.Phase, ButlerDoing)] = [
            (.sleeping, .ready), (.listening, .listening), (.heard, .listening), (.reading, .thinking),
            (.thinking, .thinking), (.preparing, .thinking), (.approving, .needsYou), (.executing, .thinking),
            (.speaking, .speaking),
        ]
        for (phase, kind) in kinds {
            XCTAssertEqual(LockButler.kind(phase, pilot: false, asking: false), kind)
            XCTAssertEqual(LockButler.kind(phase, pilot: false, asking: true), .needsYou)
            XCTAssertEqual(LockButler.kind(phase, pilot: true, asking: false), phase == .approving ? .needsYou : .guiding)
        }
    }

    func testWordsAreShortAndStaleSaysReady() {
        for kind in ButlerDoing.allCases {
            XCTAssertFalse("\(kind.words)".isEmpty)
            XCTAssertTrue("\(kind.words)".count <= 40)
            XCTAssertFalse("\(kind.symbol)".isEmpty)
            XCTAssertEqual(kind.shown(stale: true), .ready)
            XCTAssertEqual(kind.shown(stale: false), kind)
        }
    }

    func testOnlyTheFixedKindsCrossOver() throws {
        let data = try JSONEncoder().encode(ButlerDoing.allCases)
        XCTAssertEqual(try JSONDecoder().decode([ButlerDoing].self, from: data), ButlerDoing.allCases)
        XCTAssertNil(try? JSONDecoder().decode([ButlerDoing].self, from: Data(#"["my secret"]"#.utf8)))
    }

    func testStopStopsHimAndKeepsWhatWaits() {
        let a = Assistant()
        a.pendingAction = PendingAction(url: URL(string: "tel:1")!, label: "Call")
        a.phase = .speaking
        LockButler.stop(a)
        XCTAssertFalse(a.phase == .speaking)
        XCTAssertNotNil(a.pendingAction)
    }

    func testThePilotsQuestionAsksForTheOwner() {
        let a = Assistant.shared, before = a.pilot, pilot = PilotController()
        defer { a.pilot = before }
        a.pilot = pilot
        XCTAssertNotEqual(LockButler.shared.doing(), .needsYou)
        pilot.needsOwner = true
        XCTAssertEqual(LockButler.shared.doing(), .needsYou, "he is still in another app")
        pilot.needsOwner = false
        pilot.confirmation = .init(summary: "Send it", reasons: ["It contacts someone"])
        XCTAssertEqual(LockButler.shared.doing(), .needsYou)
    }
}
