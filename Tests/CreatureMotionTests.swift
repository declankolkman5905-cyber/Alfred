import SwiftUI
import XCTest
@testable import Jarvis

/// Alfred's zoom when a second mode change arrives while the view is still moving.
final class CreatureMotionTests: XCTestCase {
    private func interrupted(_ a: Assistant.Phase, _ b: Assistant.Phase, after gap: Double) -> (before: CreatureMotion, after: CreatureMotion) {
        let m = CreatureMotion(settledIn: a).changing(from: a, at: 1000)
        return (m, m.changing(from: b, at: 1000 + gap))
    }

    func testAnInterruptedZoomNeverFadesTwoPoses() {
        for gap in [0.05, 0.15, 0.25] {
            for b in [Assistant.Phase.sleeping, .preparing, .thinking] {
                XCTAssertNil(interrupted(.speaking, b, after: gap).after.fadingPose, "\(b.rawValue), \(gap) s")
            }
        }
    }

    func testAtFullLengthTheOldPoseStillFades() {
        XCTAssertEqual(CreatureMotion(settledIn: .thinking).changing(from: .thinking, at: 1000).fadingPose, "thinking")
        XCTAssertEqual(interrupted(.speaking, .thinking, after: 1).after.fadingPose, "thinking")
    }

    func testAnInterruptionNeverMovesHisHeadAtOnce() {
        for (a, b, c) in [(Assistant.Phase.speaking, Assistant.Phase.sleeping, Assistant.Phase.listening),
                          (.speaking, .thinking, .heard), (.thinking, .speaking, .listening), (.heard, .speaking, .sleeping)] {
            for gap in [0.05, 0.15, 0.25] {
                let m = interrupted(a, b, after: gap), t = 1000 + gap
                XCTAssertEqual(m.after.head(in: c, at: t), m.before.head(in: b, at: t), "\(a.rawValue), \(b.rawValue), \(c.rawValue), \(gap) s")
                XCTAssertEqual(m.after.zoom(in: c, at: t), m.before.zoom(in: b, at: t))
                let end = m.after.head(in: c, at: t + 1), place = ButlerCard.head(in: CreatureDrawing.pose(c))
                XCTAssertLessThan(abs(end.x - place.x) + abs(end.y - place.y), 0.0001)
            }
        }
    }
}
