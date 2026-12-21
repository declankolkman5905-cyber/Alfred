// Makes the app icon from the owner's pictures: his face in front of the night city.
// The build compiles this for the Mac and runs it from the repository root: icon-maker <output.png>
import CoreGraphics
import Foundation
import ImageIO

/// The pictures are in App/Butler, or in the folder named by ALFRED_ART.
func picture(_ name: String) -> CGImage {
    let folder = ProcessInfo.processInfo.environment["ALFRED_ART"] ?? "App/Butler"
    let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fatalError("Missing picture: \(url.path)") }
    return image
}

func makeIcon(to path: String) {
    let size: CGFloat = 1024
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    // No alpha channel: iOS refuses see-through icons.
    guard let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fatalError("Could not make the drawing area") }
    ctx.interpolationQuality = .high

    // The city fills the icon from its top edge, so the moon shows.
    let city = picture("butler-city.png")
    let cityHeight = size * CGFloat(city.height) / CGFloat(city.width)
    ctx.draw(city, in: CGRect(x: 0, y: size - cityHeight, width: size, height: cityHeight))

    // Darker towards the corners.
    let shades = [CGColor(red: 0, green: 0, blue: 0, alpha: 0), CGColor(red: 0, green: 0, blue: 0, alpha: 0.35)] as CFArray
    let middle = CGPoint(x: size / 2, y: size / 2)
    if let vignette = CGGradient(colorsSpace: space, colors: shades, locations: [0.35, 1]) {
        ctx.drawRadialGradient(vignette, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: size * 0.72, options: .drawsAfterEndLocation)
    }

    // His face, with a shadow so he stands out. His shoulders run off the bottom edge.
    let face = picture("butler-talk-closed.png")
    let width: CGFloat = 1000, height = width * CGFloat(face.height) / CGFloat(face.width)
    ctx.setShadow(offset: .zero, blur: 40, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.6))
    ctx.draw(face, in: CGRect(x: (size - width) / 2, y: size - 70 - height, width: width, height: height))

    guard let image = ctx.makeImage(),
          let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else {
        fatalError("Could not prepare the icon")
    }
    CGImageDestinationAddImage(out, image, nil)
    guard CGImageDestinationFinalize(out) else { fatalError("Could not write the icon") }
    print("Icon saved")
}

guard CommandLine.arguments.count > 1 else { fatalError("Usage: icon-maker <output.png>") }
makeIcon(to: CommandLine.arguments[1])
