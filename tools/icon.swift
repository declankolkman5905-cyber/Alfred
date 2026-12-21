import Foundation
import CoreGraphics
import ImageIO

// Draws the app icon: a cartoon butler taking a bow, in comic-book style (bold ink outlines, flat colour
// with one cel-shade tone per surface, halftone dots) on a navy sunburst with brass accents. No text.
// Colours match App/Theme.swift. Run by the build: icon-maker <output.png>

func makeIcon(to path: String) {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
                              bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        fatalError("Could not create the canvas")
    }
    // Draw with y pointing down, like the app's own drawing.
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)

    func hex(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: a)
    }
    let navy = hex(0x0B1222), navyLight = hex(0x1C2A44)
    let brass = hex(0xD4B06A), brassShade = hex(0x9C7E3E)
    let cream = hex(0xF6F3EC), creamShade = hex(0xDAD5CB)
    let coat = hex(0x15171C), coatSheen = hex(0x2A2E36), trouser = hex(0x3A4254)
    let skin = hex(0xEBC9AE), skinShade = hex(0xD2A88B)
    let hair = hex(0xC3C8CF), hairShade = hex(0x8E949C), brow = hex(0x7D838C)
    let ink = hex(0x1B1F27)
    let line: CGFloat = 26

    func fill(_ path: CGPath, _ color: CGColor) { ctx.addPath(path); ctx.setFillColor(color); ctx.fillPath() }
    func stroke(_ path: CGPath, _ color: CGColor = ink, _ width: CGFloat = line) {
        ctx.addPath(path); ctx.setStrokeColor(color); ctx.setLineWidth(width)
        ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.strokePath()
    }
    /// A filled shape with its ink outline.
    func shape(_ path: CGPath, _ color: CGColor, width: CGFloat = line) { fill(path, color); stroke(path, ink, width) }
    func poly(_ pts: [(CGFloat, CGFloat)]) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: pts[0].0, y: pts[0].1))
        for q in pts.dropFirst() { p.addLine(to: CGPoint(x: q.0, y: q.1)) }
        p.closeSubpath()
        return p
    }
    func oval(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2), transform: nil)
    }
    /// The cel-shade tone: `tone` fills only the part of `base` that `cut` covers.
    func cel(_ base: CGPath, _ cut: CGPath, _ tone: CGColor) {
        ctx.saveGState(); ctx.addPath(base); ctx.clip(); fill(cut, tone); ctx.restoreGState()
    }
    /// Ben-Day dots on a staggered grid, only inside `base`.
    func dots(in base: CGPath, _ color: CGColor, pitch: CGFloat, radius: CGFloat, within: CGRect) {
        ctx.saveGState(); ctx.addPath(base); ctx.clip(); ctx.setFillColor(color)
        var row = 0
        var y = within.minY
        while y <= within.maxY {
            var x = within.minX + (row % 2 == 0 ? 0 : pitch / 2)
            while x <= within.maxX {
                ctx.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                x += pitch
            }
            y += pitch * 0.866; row += 1
        }
        ctx.restoreGState()
    }

    // 1. Navy sunburst with halftone dots that thin out along the dark rays.
    fill(CGPath(rect: CGRect(x: 0, y: 0, width: 1024, height: 1024), transform: nil), navy)
    let hub = CGPoint(x: 512, y: 540)
    let rays = 24
    for i in 0..<rays {
        let a0 = CGFloat(i) * 2 * .pi / CGFloat(rays), a1 = a0 + .pi / CGFloat(rays)
        let wedge = CGMutablePath()
        wedge.move(to: hub)
        wedge.addLine(to: CGPoint(x: hub.x + 1400 * cos(a0), y: hub.y + 1400 * sin(a0)))
        wedge.addLine(to: CGPoint(x: hub.x + 1400 * cos(a1), y: hub.y + 1400 * sin(a1)))
        wedge.closeSubpath()
        fill(wedge, navyLight)
    }
    ctx.setFillColor(hex(0x2C3D5E))
    var gy: CGFloat = 0
    var gr = 0
    while gy < 1024 {
        var gx: CGFloat = gr % 2 == 0 ? 0 : 17
        while gx < 1024 {
            let d = hypot(gx - hub.x, gy - hub.y)
            let r = max(0, 8.5 - (d - 330) / 70)
            if r > 0.8 { ctx.fillEllipse(in: CGRect(x: gx - r, y: gy - r, width: r * 2, height: r * 2)) }
            gx += 34
        }
        gy += 29.4; gr += 1
    }

    // 2. Brass medallion behind the butler.
    let disc = oval(512, 548, 345, 345)
    fill(disc, brass)
    ctx.saveGState(); ctx.addPath(disc); ctx.clip()
    let lit = CGMutablePath(); lit.addEllipse(in: CGRect(x: 512 - 345 - 70, y: 548 - 345 - 60, width: 690, height: 690))
    ctx.addPath(CGPath(rect: CGRect(x: 0, y: 0, width: 1024, height: 1024), transform: nil))
    ctx.addPath(lit)
    ctx.setFillColor(brassShade); ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()
    dots(in: disc, brass, pitch: 20, radius: 4.2, within: CGRect(x: 300, y: 500, width: 600, height: 420))
    stroke(disc, ink, 30)
    stroke(oval(512, 548, 318, 318), brass, 7)

    // 3. The butler, bowing about 30 degrees, facing right.
    ctx.saveGState()
    ctx.translateBy(x: -22, y: 8)
    let hip = CGPoint(x: 440, y: 612), sh = CGPoint(x: 572, y: 388)
    let ux = (sh.x - hip.x), uy = (sh.y - hip.y), ul = hypot(ux, uy)
    let ax = ux / ul, ay = uy / ul          // along the spine, up and forward
    let nx = -ay, ny = ax                    // across the body, towards his front
    func body(_ t: CGFloat, _ s: CGFloat) -> (CGFloat, CGFloat) { (hip.x + ax * ul * t + nx * s, hip.y + ay * ul * t + ny * s) }

    // Legs and shoes
    let legBack = poly([(424, 600), (486, 600), (470, 868), (410, 868)])
    shape(legBack, trouser)
    let legFront = poly([(452, 600), (520, 600), (528, 868), (468, 868)])
    shape(legFront, trouser)
    cel(legFront, poly([(452, 600), (480, 600), (492, 868), (468, 868)]), hex(0x2A3040))
    shape(poly([(398, 868), (472, 868), (480, 904), (392, 904)]), coat)
    let shoeFront = CGMutablePath()
    shoeFront.move(to: CGPoint(x: 466, y: 866)); shoeFront.addLine(to: CGPoint(x: 534, y: 866))
    shoeFront.addQuadCurve(to: CGPoint(x: 590, y: 904), control: CGPoint(x: 580, y: 872))
    shoeFront.addLine(to: CGPoint(x: 462, y: 904)); shoeFront.closeSubpath()
    shape(shoeFront, coat)

    // Tailcoat: the torso, with two tails hanging behind.
    let tails = poly([(392, 560), (330, 770), (398, 724), (432, 790), (486, 640)])
    shape(tails, coat)
    cel(tails, poly([(432, 790), (470, 700), (486, 640), (440, 640)]), coatSheen)
    let torso = poly([body(0, -78), body(1, -78), body(1, 78), body(0, 78)])
    let torsoPath = CGMutablePath()
    torsoPath.addPath(torso)
    torsoPath.addPath(oval(sh.x, sh.y, 82, 82))
    shape(torsoPath, coat)
    // Cel-shade tone on the front of the coat, and halftone on its lower back.
    cel(torso, poly([body(0, 8), body(1, 8), body(1, 78), body(0, 78)]), coatSheen)
    dots(in: torso, hex(0x000000, 0.55), pitch: 17, radius: 3.4, within: CGRect(x: 360, y: 470, width: 160, height: 160))
    // Shirt front and waistcoat edge, brass buttons
    let shirt = poly([body(0.05, 52), body(0.98, 52), body(0.98, 82), body(0.05, 82)])
    shape(shirt, cream, width: 14)
    for t: CGFloat in [0.25, 0.5] {
        let b = body(t, 66)
        shape(oval(b.0, b.1, 11, 11), brass, width: 6)
    }

    // Upper arm over the chest, forearm folded across it, gloved hand.
    let arm = CGMutablePath()
    let sx = sh.x - 6, sy = sh.y + 22
    arm.move(to: CGPoint(x: sx - 34, y: sy - 8))
    arm.addCurve(to: CGPoint(x: 626, y: 560), control1: CGPoint(x: sx - 6, y: sy + 70), control2: CGPoint(x: 598, y: 500))
    arm.addLine(to: CGPoint(x: 560, y: 560))
    arm.addCurve(to: CGPoint(x: sx + 38, y: sy + 8), control1: CGPoint(x: 540, y: 520), control2: CGPoint(x: sx + 40, y: sy + 60))
    arm.closeSubpath()
    shape(arm, coat)
    cel(arm, poly([(560, 440), (640, 440), (640, 580), (560, 580)]), coatSheen)
    let forearm = poly([(620, 566), (556, 574), (528, 486), (590, 462)])
    shape(forearm, coat)
    shape(poly([(590, 462), (528, 486), (522, 516), (590, 500)]), brass, width: 14) // cuff link band
    let glove = oval(548, 456, 46, 40)
    shape(glove, cream)
    cel(glove, oval(540, 482, 60, 34), creamShade)
    stroke({ let f = CGMutablePath(); f.move(to: CGPoint(x: 530, y: 432)); f.addLine(to: CGPoint(x: 568, y: 470)); return f }(), ink, 9)

    // Wing collar and bow tie
    let collar = poly([(584, 368), (640, 346), (668, 392), (610, 416)])
    shape(collar, cream, width: 16)
    let tie = CGMutablePath()
    tie.move(to: CGPoint(x: 636, y: 398))
    tie.addLine(to: CGPoint(x: 588, y: 376)); tie.addLine(to: CGPoint(x: 584, y: 424)); tie.closeSubpath()
    tie.move(to: CGPoint(x: 636, y: 398))
    tie.addLine(to: CGPoint(x: 688, y: 384)); tie.addLine(to: CGPoint(x: 684, y: 438)); tie.closeSubpath()
    shape(tie, hex(0x0D0E11), width: 16)
    shape(oval(636, 402, 15, 15), brass, width: 9)

    // Head, drawn facing right and tipped forward.
    ctx.saveGState()
    ctx.translateBy(x: 650, y: 286)
    ctx.rotate(by: 0.5)
    let ear = oval(-14, 14, 20, 30)
    let face = CGMutablePath()
    face.move(to: CGPoint(x: 60, y: -70))
    face.addCurve(to: CGPoint(x: 78, y: 8), control1: CGPoint(x: 74, y: -50), control2: CGPoint(x: 76, y: -14))
    face.addLine(to: CGPoint(x: 104, y: 36)) // nose
    face.addQuadCurve(to: CGPoint(x: 76, y: 46), control: CGPoint(x: 96, y: 52))
    face.addCurve(to: CGPoint(x: 18, y: 96), control1: CGPoint(x: 78, y: 78), control2: CGPoint(x: 52, y: 96))
    face.addCurve(to: CGPoint(x: -66, y: 40), control1: CGPoint(x: -30, y: 98), control2: CGPoint(x: -66, y: 74))
    face.addLine(to: CGPoint(x: -66, y: -60))
    face.closeSubpath()
    shape(face, skin)
    cel(face, poly([(-70, 56), (80, 56), (80, 110), (-70, 110)]), skinShade)
    dots(in: face, hex(0x8A5F48, 0.55), pitch: 15, radius: 3, within: CGRect(x: -70, y: 34, width: 160, height: 66))
    shape(ear, skinShade, width: 16)
    // Silver hair over the crown and back of the head, combed back
    let hairCap = CGMutablePath()
    hairCap.move(to: CGPoint(x: 66, y: -62))
    hairCap.addCurve(to: CGPoint(x: -20, y: -102), control1: CGPoint(x: 52, y: -100), control2: CGPoint(x: 14, y: -108))
    hairCap.addCurve(to: CGPoint(x: -82, y: -6), control1: CGPoint(x: -66, y: -98), control2: CGPoint(x: -92, y: -56))
    hairCap.addCurve(to: CGPoint(x: -58, y: 54), control1: CGPoint(x: -78, y: 20), control2: CGPoint(x: -72, y: 40))
    hairCap.addLine(to: CGPoint(x: -40, y: 20))
    hairCap.addQuadCurve(to: CGPoint(x: 6, y: -26), control: CGPoint(x: -30, y: -20))
    hairCap.addQuadCurve(to: CGPoint(x: 66, y: -62), control: CGPoint(x: 40, y: -22))
    hairCap.closeSubpath()
    shape(hairCap, hair)
    cel(hairCap, poly([(-100, -4), (-20, 20), (-50, 60), (-100, 60)]), hairShade)
    stroke({ let h = CGMutablePath(); h.move(to: CGPoint(x: 30, y: -80)); h.addQuadCurve(to: CGPoint(x: -34, y: -70), control: CGPoint(x: -4, y: -92)); return h }(), cream, 9)
    // Closed, contented eye with a brow, a small moustache and a smile
    let eye = CGMutablePath()
    eye.move(to: CGPoint(x: 36, y: -4)); eye.addQuadCurve(to: CGPoint(x: 70, y: -2), control: CGPoint(x: 53, y: 18))
    stroke(eye, ink, 11)
    let browLine = CGMutablePath()
    browLine.move(to: CGPoint(x: 30, y: -24)); browLine.addQuadCurve(to: CGPoint(x: 72, y: -26), control: CGPoint(x: 52, y: -38))
    stroke(browLine, brow, 13)
    let stache = CGMutablePath()
    stache.move(to: CGPoint(x: 46, y: 44))
    stache.addQuadCurve(to: CGPoint(x: 92, y: 48), control: CGPoint(x: 70, y: 34))
    stache.addQuadCurve(to: CGPoint(x: 80, y: 66), control: CGPoint(x: 96, y: 64))
    stache.addQuadCurve(to: CGPoint(x: 46, y: 44), control: CGPoint(x: 60, y: 62))
    shape(stache, hair, width: 12)
    let smile = CGMutablePath()
    smile.move(to: CGPoint(x: 40, y: 72)); smile.addQuadCurve(to: CGPoint(x: 68, y: 72), control: CGPoint(x: 54, y: 82))
    stroke(smile, ink, 8)
    ctx.restoreGState()

    ctx.restoreGState()

    // 4. Save as PNG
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
