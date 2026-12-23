// Cuts the butler's face for the Live Activity: a round 132 px picture of his head on a warm grey disc.
// Run from the repository root:  swift tools/lock-face/main.swift
import CoreGraphics
import Foundation
import ImageIO

let source = URL(fileURLWithPath: "App/Butler/butler-standby.png")
let target = URL(fileURLWithPath: "Widgets/ButlerFace.png")
// The square around his head, in the source's pixels from the top left.
let head = CGRect(x: 257, y: 4, width: 220, height: 220)
let side = 132

guard let read = CGImageSourceCreateWithURL(source as CFURL, nil),
      let cut = CGImageSourceCreateImageAtIndex(read, 0, nil)?.cropping(to: head),
      let draw = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fatalError("cannot read the picture") }
let whole = CGRect(x: 0, y: 0, width: side, height: side)
draw.addEllipse(in: whole)
draw.clip()
draw.setFillColor(CGColor(red: 0.55, green: 0.51, blue: 0.45, alpha: 1))
draw.fill(whole)
draw.interpolationQuality = .high
draw.draw(cut, in: whole)
guard let image = draw.makeImage(),
      let write = CGImageDestinationCreateWithURL(target as CFURL, "public.png" as CFString, 1, nil) else { fatalError("cannot write") }
CGImageDestinationAddImage(write, image, nil)
guard CGImageDestinationFinalize(write) else { fatalError("cannot write") }
