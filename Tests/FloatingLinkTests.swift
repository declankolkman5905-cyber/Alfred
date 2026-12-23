import CoreGraphics
import ImageIO
import UltronKit
import XCTest
@testable import Jarvis

@MainActor
final class FloatingLinkTests: XCTestCase {
    private func picture(_ width: Int = 4, _ height: Int = 8) -> CGImage {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }

    private func frame() -> PilotFrame {
        let data = NSMutableData()
        let out = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(out, picture(100, 200), nil)
        CGImageDestinationFinalize(out)
        return PilotFrame(jpeg: data as Data, width: 100, height: 200, capturedAt: Date())
    }

    func testWantedRule() {
        for on in [false, true] {
            for pilot in [false, true] {
                for listen in [false, true] {
                    for mic in [false, true] {
                        XCTAssertEqual(FloatingLink.wanted(switchOn: on, pilotBusy: pilot, alwaysListen: listen, micRunning: mic),
                                       on && (pilot || (listen && mic)), "\(on) \(pilot) \(listen) \(mic)")
                    }
                }
            }
        }
    }

    func testEveryPhaseHasItsPose() {
        let poses: [(Assistant.Phase, FloatingScene.Pose)] = [
            (.sleeping, .standby), (.listening, .listening), (.heard, .listening), (.reading, .standby),
            (.thinking, .thinking), (.preparing, .standby), (.approving, .tray), (.executing, .thinking), (.speaking, .talking),
        ]
        for (phase, pose) in poses { XCTAssertEqual(FloatingLink.pose(phase), pose, phase.rawValue) }
    }

    func testPointingPutsTheSpotBetweenZeroAndOne() {
        let pilot = PilotController()
        pilot.keep(frame())
        pilot.show(.point(x: 25, y: 150, text: String(repeating: "a", count: 100), region: "near the bottom"))
        XCTAssertEqual(FloatingLink.target?.spot, CGPoint(x: 0.25, y: 0.75))
        XCTAssertEqual(FloatingLink.caption?.count, 80)
        let first = FloatingLink.target?.id ?? 0

        pilot.show(.point(x: -5, y: 900, text: "Tap", region: ""))
        XCTAssertEqual(FloatingLink.target?.spot, CGPoint(x: 0, y: 1))
        XCTAssertEqual(FloatingLink.target?.id, first + 1)

        pilot.show(.say("Well done"))
        XCTAssertNil(FloatingLink.target)
        XCTAssertNil(FloatingLink.caption)
    }

    func testStopTakesTheTargetAndTheFrameAway() {
        let pilot = PilotController()
        pilot.keep(frame())
        pilot.show(.point(x: 1, y: 1, text: "Tap", region: ""))
        XCTAssertNotNil(FloatingLink.target)
        pilot.stop()
        XCTAssertNil(FloatingLink.target)
        XCTAssertNil(FloatingLink.caption)
        pilot.show(.point(x: 1, y: 1, text: "Tap", region: ""))
        XCTAssertNil(FloatingLink.target)
    }

    func testNothingPrivateWhenLocked() {
        let target = FloatingScene.Target(id: 1, picture: picture(), spot: .zero)
        let open = FloatingLink.scene(phase: .speaking, level: 3, target: target, caption: "Tap Save", locked: false, sharing: true)
        XCTAssertNotNil(open.target)
        XCTAssertEqual(open.caption, "Tap Save")
        XCTAssertEqual(open.level, 1)
        let locked = FloatingLink.scene(phase: .speaking, level: 0, target: target, caption: "Tap Save", locked: true, sharing: true)
        XCTAssertNil(locked.target)
        XCTAssertNil(locked.caption)
        XCTAssertNil(FloatingLink.scene(phase: .speaking, level: 0, target: target, caption: nil, locked: false, sharing: false).target)
    }

    func testThePilotIsToldToIgnoreTheWindow() {
        XCTAssertTrue(PilotController.prompt(goal: "x", history: []).contains("floating window with a butler is Alfred himself"))
    }

    @MainActor func testHeTalksInTheWindowDuringAPilotRun() {
        XCTAssertEqual(FloatingLink.scene(phase: .sleeping, speaking: true, level: 0.5, target: nil, caption: nil, locked: false, sharing: true).pose, .talking)
        XCTAssertEqual(FloatingLink.scene(phase: .sleeping, level: 0, target: nil, caption: nil, locked: false, sharing: true).pose, .standby)
    }
}
