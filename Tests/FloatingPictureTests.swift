import CoreGraphics
import XCTest
@testable import Jarvis

final class FloatingPictureTests: XCTestCase {
    func testTheCropKeepsTheSpotAndStaysInside() {
        let values: [CGFloat] = [0, 0.03, 0.5, 0.97, 1]
        for picture in [CGSize(width: 590, height: 1280), CGSize(width: 1280, height: 590)] {
            for x in values {
                for y in values {
                    let r = FloatingPicture.crop(spot: CGPoint(x: x, y: y), of: picture)
                    let p = CGPoint(x: x * picture.width, y: y * picture.height)
                    let slack: CGFloat = 0.001
                    XCTAssertTrue(r.insetBy(dx: -slack, dy: -slack).contains(p), "\(p) outside \(r)")
                    XCTAssertGreaterThanOrEqual(r.minX, -slack)
                    XCTAssertGreaterThanOrEqual(r.minY, -slack)
                    XCTAssertLessThanOrEqual(r.maxX, picture.width + slack)
                    XCTAssertLessThanOrEqual(r.maxY, picture.height + slack)
                    XCTAssertLessThanOrEqual(abs(r.width / r.height - FloatingPicture.size.width / FloatingPicture.size.height), slack)
                    XCTAssertLessThanOrEqual(r.width, picture.width * 0.62 + slack)
                }
            }
        }
    }

    func testWithoutAnyPictureTheCanvasIsStillPainted() {
        let width = Int(FloatingPicture.size.width), height = Int(FloatingPicture.size.height)
        for pose in [FloatingScene.Pose.standby, .listening, .talking] {
            let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            FloatingPicture.draw(FloatingScene(pose: pose, level: 0.5), time: 1, since: 1, in: ctx) { _ in nil }
            let pixels = ctx.data!.assumingMemoryBound(to: UInt8.self)
            for (x, y) in [(0, 0), (width - 1, 0), (width / 2, height / 2), (0, height - 1), (width - 1, height - 1)] {
                XCTAssertEqual(pixels[(y * width + x) * 4 + 3], 255, "\(pose) at \(x), \(y)")
            }
        }
    }
}
