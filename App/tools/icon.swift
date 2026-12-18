import Foundation
import CoreGraphics
import ImageIO

// Draws the Alfred icon: a metallic gold "A" in a gold frame on a dark red background.
// Run by the build: icon-maker <output.png>

func makeIcon(to path: String) {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
                              bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        fatalError("Could not create the canvas")
    }
    let mid = CGPoint(x: 512, y: 512)

    func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: r, green: g, blue: b, alpha: a)
    }
    func gradient(_ colors: [CGColor], _ stops: [CGFloat]) -> CGGradient {
        CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: stops)!
    }
    func frame(inset: CGFloat, corner: CGFloat, width: CGFloat, color: CGColor) {
        let rect = CGRect(x: inset, y: inset, width: 1024 - inset * 2, height: 1024 - inset * 2)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil))
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.strokePath()
    }

    // 1. Dark red background
    ctx.drawRadialGradient(gradient([rgb(0.36, 0.05, 0.03), rgb(0.04, 0, 0)], [0, 1]),
                           startCenter: mid, startRadius: 0, endCenter: mid, endRadius: 730,
                           options: [.drawsAfterEndLocation])

    // 2. Gold frame with a thin red line inside it
    frame(inset: 64, corner: 190, width: 18, color: rgb(1.0, 0.78, 0.22))
    frame(inset: 92, corner: 162, width: 6, color: rgb(0.80, 0.10, 0.08))

    // 3. Soft gold glow behind the letter
    ctx.drawRadialGradient(gradient([rgb(1.0, 0.70, 0.20, 0.35), rgb(1.0, 0.55, 0.10, 0)], [0, 1]),
                           startCenter: mid, startRadius: 0, endCenter: mid, endRadius: 380,
                           options: [])

    // 4. The letter A: outer shape plus the hole above the crossbar
    let letter = CGMutablePath()
    letter.addLines(between: [
        CGPoint(x: 290, y: 205), CGPoint(x: 512, y: 815), CGPoint(x: 734, y: 205),
        CGPoint(x: 638, y: 205), CGPoint(x: 592.5, y: 330), CGPoint(x: 431.5, y: 330),
        CGPoint(x: 386, y: 205)
    ])
    letter.closeSubpath()
    letter.addLines(between: [CGPoint(x: 459, y: 405), CGPoint(x: 565, y: 405), CGPoint(x: 512, y: 551)])
    letter.closeSubpath()

    // Metallic gold fill: bright at the top, darker at the bottom
    ctx.saveGState()
    ctx.addPath(letter)
    ctx.clip(using: .evenOdd)
    ctx.drawLinearGradient(gradient([rgb(1.0, 0.93, 0.62), rgb(1.0, 0.76, 0.20), rgb(0.70, 0.45, 0.06)],
                                    [0, 0.5, 1]),
                           start: CGPoint(x: 512, y: 815), end: CGPoint(x: 512, y: 205), options: [])
    ctx.restoreGState()

    // Thin dark edge so the letter looks crisp
    ctx.addPath(letter)
    ctx.setStrokeColor(rgb(0.40, 0.22, 0.02))
    ctx.setLineWidth(4)
    ctx.setLineJoin(.miter)
    ctx.strokePath()

    // 5. Save as PNG
    guard let image = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                     "public.png" as CFString, 1, nil) else {
        fatalError("Could not prepare the PNG")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("Could not write the PNG") }
    print("Icon saved")
}

guard CommandLine.arguments.count > 1 else { fatalError("Usage: icon-maker <output.png>") }
makeIcon(to: CommandLine.arguments[1])
