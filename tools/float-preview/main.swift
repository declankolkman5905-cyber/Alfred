import CoreGraphics
import CoreText
import Foundation
import ImageIO

// Draws the floating window's scenes to PNG files. Run from the repository's folder:
//   swiftc -o <out>/preview tools/float-preview/main.swift App/FloatingPicture.swift App/FloatingScene.swift && <out>/preview <out>

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")

func art(_ name: String) -> CGImage? {
    let url = URL(fileURLWithPath: "App/Butler/butler-\(name).png")
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

/// A bitmap with its origin at the top left.
func canvas(_ width: Int, _ height: Int) -> CGContext {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)
    return ctx
}

func save(_ picture: CGImage, _ name: String) {
    let url = out.appendingPathComponent(name)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, picture, nil)
    precondition(CGImageDestinationFinalize(destination), "could not write \(url.path)")
}

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }

/// A made-up phone screen with a green Play button at the spot.
func phone(_ spot: CGPoint) -> CGImage {
    let ctx = canvas(590, 1280)
    func box(_ rect: CGRect, _ fill: CGColor, _ radius: CGFloat = 20) {
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setFillColor(fill)
        ctx.fillPath()
    }
    box(CGRect(x: 0, y: 0, width: 590, height: 1280), color(0.95, 0.95, 0.97), 0)
    box(CGRect(x: 0, y: 0, width: 590, height: 150), color(0.55, 0.3, 0.75), 0)
    box(CGRect(x: 30, y: 80, width: 250, height: 36), color(1, 1, 1))
    for row in 0..<8 {
        let y = 180 + CGFloat(row) * 135
        box(CGRect(x: 24, y: y, width: 542, height: 115), color(1, 1, 1))
        box(CGRect(x: 44, y: y + 20, width: 75, height: 75), color(0.98, 0.65, 0.25))
        box(CGRect(x: 140, y: y + 30, width: 270, height: 20), color(0.25, 0.25, 0.3), 8)
        box(CGRect(x: 140, y: y + 68, width: 180, height: 16), color(0.7, 0.7, 0.74), 8)
    }
    let c = CGPoint(x: spot.x * 590, y: spot.y * 1280)
    box(CGRect(x: c.x - 70, y: c.y - 32, width: 140, height: 64), color(0.18, 0.7, 0.35), 32)
    ctx.setFillColor(color(1, 1, 1))
    ctx.move(to: CGPoint(x: c.x - 11, y: c.y - 15))
    ctx.addLine(to: CGPoint(x: c.x + 17, y: c.y))
    ctx.addLine(to: CGPoint(x: c.x - 11, y: c.y + 15))
    ctx.fillPath()
    return ctx.makeImage()!
}

func guide(_ x: CGFloat, _ y: CGFloat, _ caption: String) -> FloatingScene {
    let spot = CGPoint(x: x, y: y)
    return FloatingScene(pose: .talking, level: 0.5, caption: caption,
                         target: .init(id: 1, picture: phone(spot), spot: spot))
}

let scenes: [(String, FloatingScene)] = [
    ("1-standby", FloatingScene()),
    ("2-listening", FloatingScene(pose: .listening, level: 0.6)),
    ("3-talking", FloatingScene(pose: .talking, level: 0.5, caption: "Very good. Let us begin.")),
    ("4-middle", guide(0.5, 0.5, "Tap the green Play button.")),
    ("5-bottom-right", guide(0.86, 0.95, "Tap Play.")),
    ("6-top-left", guide(0.14, 0.06, "Now tap the green Play button at the very top, and then wait a moment for the next page to open.")),
]

let drawn = scenes.map { name, scene -> CGImage in
    let ctx = canvas(480, 688)
    FloatingPicture.draw(scene, time: 1.0, since: 1.0, in: ctx, art: art)
    let picture = ctx.makeImage()!
    save(picture, name + ".png")
    return picture
}

let cell = CGSize(width: 300, height: 430)
let sheet = canvas(Int(cell.width + 8) * drawn.count, Int(cell.height))
for (i, picture) in drawn.enumerated() {
    sheet.saveGState()
    sheet.translateBy(x: CGFloat(i) * (cell.width + 8), y: cell.height)
    sheet.scaleBy(x: 1, y: -1)
    sheet.interpolationQuality = .high
    sheet.draw(picture, in: CGRect(origin: .zero, size: cell))
    sheet.restoreGState()
}
save(sheet.makeImage()!, "sheet.png")
