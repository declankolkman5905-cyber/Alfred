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

    // The right-hand part of the city, below the moon and clear of the searchlight.
    let city = picture("butler-city.png")
    let cityWidth: CGFloat = 1862, cityHeight = cityWidth * CGFloat(city.height) / CGFloat(city.width)
    ctx.draw(city, in: CGRect(x: size - cityWidth, y: size - cityHeight * 0.71, width: cityWidth, height: cityHeight))

    // Darker towards the corners.
    let shades = [CGColor(red: 0, green: 0, blue: 0, alpha: 0), CGColor(red: 0, green: 0, blue: 0, alpha: 0.35)] as CFArray
    let middle = CGPoint(x: size / 2, y: size / 2)
    if let vignette = CGGradient(colorsSpace: space, colors: shades, locations: [0.35, 1]) {
        ctx.drawRadialGradient(vignette, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: size * 0.72, options: .drawsAfterEndLocation)
    }

    // Night at street level, so the straight sides of his picture do not show.
    let dusk = [CGColor(red: 0.03, green: 0.03, blue: 0.035, alpha: 0), CGColor(red: 0.03, green: 0.03, blue: 0.035, alpha: 1)] as CFArray
    if let night = CGGradient(colorsSpace: space, colors: dusk, locations: [0, 1]) {
        ctx.drawLinearGradient(night, start: CGPoint(x: 0, y: size - 660), end: CGPoint(x: 0, y: size - 930), options: .drawsAfterEndLocation)
    }

    // The moon and its star from the same picture, whole, in the upper right corner. A soft edge blends its sky into this one.
    let grey = CGColorSpaceCreateDeviceGray(), glow = [CGColor(gray: 1, alpha: 1), CGColor(gray: 0, alpha: 1)] as CFArray
    guard let soft = CGContext(data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: grey, bitmapInfo: CGImageAlphaInfo.none.rawValue),
          let fade = CGGradient(colorsSpace: grey, colors: glow, locations: [0.72, 1]) else { fatalError("Could not make the moon") }
    let centre = CGPoint(x: 150, y: 150)
    soft.drawRadialGradient(fade, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: 150, options: [])
    guard let mask = soft.makeImage() else { fatalError("Could not make the moon") }
    let moon = CGPoint(x: 878, y: size - 158), around: CGFloat = 134 // its middle on the icon
    let moonCity = CGSize(width: 830, height: 830 * CGFloat(city.height) / CGFloat(city.width))
    ctx.saveGState()
    ctx.clip(to: CGRect(x: moon.x - around, y: moon.y - around, width: around * 2, height: around * 2), mask: mask)
    ctx.draw(city, in: CGRect(x: moon.x - moonCity.width * 0.712, y: moon.y - moonCity.height * (1 - 0.113), width: moonCity.width, height: moonCity.height))
    ctx.restoreGState()

    // His face, with a shadow so he stands out. The whole bow tie shows; his shoulders run off the bottom edge.
    let face = picture("butler-talk-closed.png")
    let width: CGFloat = 780, height = width * CGFloat(face.height) / CGFloat(face.width)
    ctx.setShadow(offset: .zero, blur: 40, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.6))
    ctx.draw(face, in: CGRect(x: (size - width) / 2, y: size - 40 - height, width: width, height: height))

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
