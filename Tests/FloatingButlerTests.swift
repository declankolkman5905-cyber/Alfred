import CoreGraphics
import CoreVideo
import XCTest
@testable import Jarvis

final class FloatingButlerTests: XCTestCase {
    func testFramesOnlyWhenWantedOrUp() {
        XCTAssertNil(FloatingRules.interval(wanted: false, isUp: false))
        XCTAssertEqual(FloatingRules.interval(wanted: true, isUp: false), 1)
        XCTAssertEqual(FloatingRules.interval(wanted: true, isUp: true), 1.0 / 12)
        XCTAssertEqual(FloatingRules.interval(wanted: false, isUp: true), 1.0 / 12)
    }

    func testClosedByOwnerOnlyWhenNothingElseCausedIt() {
        for ours in [false, true] {
            for restoring in [false, true] {
                for active in [false, true] {
                    XCTAssertEqual(FloatingRules.closedByOwner(ours: ours, restoring: restoring, active: active),
                                   !ours && !restoring && !active, "\(ours) \(restoring) \(active)")
                }
            }
        }
    }

    func testSafeSceneHidesWhatMustNotShow() {
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let picture = ctx?.makeImage() else { return XCTFail("no picture") }
        let scene = FloatingScene(caption: "Tap Save", target: .init(id: 1, picture: picture, spot: CGPoint(x: 0.5, y: 0.5)))

        let open = scene.safe(locked: false, sharing: true)
        XCTAssertNotNil(open.target)
        XCTAssertEqual(open.caption, "Tap Save")

        let ended = scene.safe(locked: false, sharing: false)
        XCTAssertNil(ended.target)
        XCTAssertEqual(ended.caption, "Tap Save")

        for sharing in [false, true] {
            let locked = scene.safe(locked: true, sharing: sharing)
            XCTAssertNil(locked.target)
            XCTAssertNil(locked.caption)
        }
    }

    func testFrameHasThePictureSize() {
        guard let buffer = FloatingFrames(surfaces: false).frame(FloatingScene(), time: 0, since: 0) else { return XCTFail("no frame") }
        XCTAssertEqual(CVPixelBufferGetWidth(buffer), Int(FloatingPicture.size.width))
        XCTAssertEqual(CVPixelBufferGetHeight(buffer), Int(FloatingPicture.size.height))
        XCTAssertNotNil(FloatingFrames.sample(buffer))
    }
}
