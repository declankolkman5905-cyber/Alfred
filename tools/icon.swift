import Foundation
import CoreGraphics
import ImageIO

// Draws the app icon: an original cartoon butler taking a bow, styled like a dramatic superhero comic-book cover
// (moody night palette, hard-edged diagonal spotlight, heavy black ink shadows, angular inking, cold rim lighting,
// and halftone dots). No text or logos. Run by the build: icon-maker <output.png>

func makeIcon(to path: String) {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
                              bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        fatalError("Could not create the canvas")
    }
    // Draw with y pointing down, matching original icon coordinates.
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)

    func hex(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat((v >> 16) & 0xFF) / 255,
                green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255,
                alpha: a)
    }

    // Palette: superhero noir night
    let bgDark = hex(0x05070D)
    let bgMid = hex(0x0B1222)
    let bgBlue = hex(0x1C2A44)
    let spotLight = hex(0x8FB3D9, 0.17)
    let rimLight = hex(0x8FB3D9)
    let ink = hex(0x07090F)
    let coat = hex(0x0E1117)
    let coatHighlight = hex(0x2A3A5A)
    let trouser = hex(0x161E2D)
    let trouserShade = hex(0x090D14)
    let shirt = hex(0xE8ECF2)
    let shirtShade = hex(0x8C9AB0)
    let skin = hex(0xE3BC9A)
    let skinShade = hex(0x2A1E1C)
    let hair = hex(0xC3C8CF)
    let hairShade = hex(0x5E6670)
    let gold = hex(0xD4B06A)

    let outerLine: CGFloat = 15
    let innerLine: CGFloat = 7

    func fill(_ path: CGPath, _ color: CGColor) {
        ctx.addPath(path)
        ctx.setFillColor(color)
        ctx.fillPath()
    }
    func stroke(_ path: CGPath, _ color: CGColor = ink, _ width: CGFloat = outerLine) {
        ctx.addPath(path)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
    func shape(_ path: CGPath, _ color: CGColor, width: CGFloat = outerLine, strokeColor: CGColor = ink) {
        fill(path, color)
        stroke(path, strokeColor, width)
    }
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
    func cel(_ base: CGPath, _ cut: CGPath, _ tone: CGColor) {
        ctx.saveGState()
        ctx.addPath(base)
        ctx.clip()
        fill(cut, tone)
        ctx.restoreGState()
    }
    func dots(in base: CGPath, _ color: CGColor, pitch: CGFloat, radius: CGFloat, within: CGRect) {
        ctx.saveGState()
        ctx.addPath(base)
        ctx.clip()
        ctx.setFillColor(color)
        var row = 0
        var y = within.minY
        while y <= within.maxY {
            var x = within.minX + (row % 2 == 0 ? 0 : pitch / 2)
            while x <= within.maxX {
                ctx.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                x += pitch
            }
            y += pitch * 0.866
            row += 1
        }
        ctx.restoreGState()
    }

    // 1. Background: near-black navy night with a subtle halftone dot field
    let bgGradColors = [bgBlue, bgMid, bgDark] as CFArray
    let bgLocations: [CGFloat] = [0.0, 0.42, 1.0]
    if let bgGrad = CGGradient(colorsSpace: cs, colors: bgGradColors, locations: bgLocations) {
        ctx.drawLinearGradient(bgGrad, start: CGPoint(x: 100, y: 0), end: CGPoint(x: 880, y: 1024), options: [])
    } else {
        fill(CGPath(rect: CGRect(x: 0, y: 0, width: 1024, height: 1024), transform: nil), bgDark)
    }

    ctx.setFillColor(hex(0x1C2A44, 0.38))
    var gy: CGFloat = 8
    var gr = 0
    while gy < 1024 {
        var gx: CGFloat = (gr % 2 == 0) ? 8 : 22
        while gx < 1024 {
            ctx.fillEllipse(in: CGRect(x: gx - 2.2, y: gy - 2.2, width: 4.4, height: 4.4))
            gx += 28
        }
        gy += 24.2
        gr += 1
    }

    // Hard-edged diagonal spotlight beam from upper left across the scene
    let spotlight = poly([(-70, -40), (360, -40), (1080, 1060), (380, 1060)])
    fill(spotlight, spotLight)
    let spotlightCore = poly([(40, -40), (240, -40), (890, 1060), (530, 1060)])
    fill(spotlightCore, hex(0x8FB3D9, 0.08))

    let beamEdge = CGMutablePath()
    beamEdge.move(to: CGPoint(x: -70, y: -40)); beamEdge.addLine(to: CGPoint(x: 380, y: 1060))
    stroke(beamEdge, hex(0x8FB3D9, 0.35), 2.5)

    // 2. The butler, bowing about 30 degrees, facing right
    // Scaled and centered to occupy ~75% of icon height (768 px) with a bold, legible silhouette
    ctx.saveGState()
    ctx.translateBy(x: -42, y: -72)
    ctx.scaleBy(x: 1.075, y: 1.075)

    let hip = CGPoint(x: 436, y: 610), sh = CGPoint(x: 568, y: 386)
    let ux = (sh.x - hip.x), uy = (sh.y - hip.y), ul = hypot(ux, uy)
    let ax = ux / ul, ay = uy / ul
    let nx = -ay, ny = ax
    func body(_ t: CGFloat, _ s: CGFloat) -> (CGFloat, CGFloat) {
        (hip.x + ax * ul * t + nx * s, hip.y + ay * ul * t + ny * s)
    }

    // Legs and shoes (heavy spot blacks on shadow side, thicker comic stance)
    let legBack = poly([(416, 598), (490, 598), (472, 868), (398, 868)])
    shape(legBack, trouserShade, width: outerLine)
    cel(legBack, poly([(398, 598), (450, 598), (438, 868), (398, 868)]), ink)

    let legFront = poly([(450, 598), (530, 598), (540, 868), (464, 868)])
    shape(legFront, trouser, width: outerLine)
    cel(legFront, poly([(450, 598), (492, 598), (502, 868), (464, 868)]), trouserShade)
    cel(legFront, poly([(450, 598), (474, 598), (484, 868), (464, 868)]), ink)
    dots(in: legFront, hex(0x07090F, 0.6), pitch: 14, radius: 2.8, within: CGRect(x: 450, y: 630, width: 90, height: 230))

    let shoeBack = poly([(386, 868), (470, 868), (478, 904), (380, 904)])
    shape(shoeBack, ink, width: outerLine)

    let shoeFront = CGMutablePath()
    shoeFront.move(to: CGPoint(x: 462, y: 866)); shoeFront.addLine(to: CGPoint(x: 540, y: 866))
    shoeFront.addQuadCurve(to: CGPoint(x: 602, y: 904), control: CGPoint(x: 592, y: 870))
    shoeFront.addLine(to: CGPoint(x: 458, y: 904)); shoeFront.closeSubpath()
    shape(shoeFront, coat, width: outerLine)
    cel(shoeFront, poly([(458, 888), (602, 888), (602, 906), (458, 906)]), ink)
    let shoeSheen = CGMutablePath()
    shoeSheen.move(to: CGPoint(x: 476, y: 872)); shoeSheen.addQuadCurve(to: CGPoint(x: 566, y: 878), control: CGPoint(x: 530, y: 870))
    stroke(shoeSheen, coatHighlight, 4)

    // Tailcoat: tails hanging behind
    let tails = poly([(386, 558), (320, 770), (394, 724), (430, 792), (486, 638)])
    shape(tails, coat, width: outerLine)
    cel(tails, poly([(320, 680), (440, 680), (440, 800), (320, 800)]), ink)
    cel(tails, poly([(430, 792), (470, 700), (486, 638), (438, 638)]), coatHighlight)

    // Torso: broader, substantial silhouette with angular superhero shadows
    let torso = poly([body(0, -90), body(1, -90), body(1, 90), body(0, 90)])
    let torsoPath = CGMutablePath()
    torsoPath.addPath(torso)
    torsoPath.addPath(oval(sh.x, sh.y, 92, 92))
    shape(torsoPath, coat, width: outerLine)
    // Key light highlight on upper chest/shoulder facing light
    cel(torso, poly([body(0.32, 14), body(1.0, 14), body(1.0, 90), body(0.32, 90)]), coatHighlight)
    // Heavy spot black shadow on underside
    cel(torso, poly([body(0, -90), body(0.50, -90), body(0.34, 90), body(0, 90)]), ink)
    dots(in: torso, hex(0x07090F, 0.55), pitch: 16, radius: 3.2, within: CGRect(x: 330, y: 440, width: 200, height: 180))

    // Shirt front and waistcoat
    let shirtPath = poly([body(0.04, 60), body(0.98, 60), body(0.98, 94), body(0.04, 94)])
    shape(shirtPath, shirt, width: innerLine)
    cel(shirtPath, poly([body(0.04, 60), body(0.55, 60), body(0.55, 94), body(0.04, 94)]), shirtShade)
    cel(shirtPath, poly([body(0.04, 60), body(0.24, 60), body(0.24, 94), body(0.04, 94)]), ink)

    // The single gold accent: an elegant pocket watch chain draped across his waistcoat
    let chain = CGMutablePath()
    let c1 = body(0.56, 56)
    let c2 = body(0.20, 60)
    let cm = body(0.36, 86)
    chain.move(to: CGPoint(x: c1.0, y: c1.1))
    chain.addQuadCurve(to: CGPoint(x: c2.0, y: c2.1), control: CGPoint(x: cm.0, y: cm.1))
    stroke(chain, gold, 5.5)
    fill(oval(c1.0, c1.1, 4.5, 4.5), gold)
    fill(oval(cm.0 + 1, cm.1 + 7, 3.5, 6), gold)

    // Upper arm and folded forearm
    let arm = CGMutablePath()
    let sx = sh.x - 6, sy = sh.y + 22
    arm.move(to: CGPoint(x: sx - 38, y: sy - 8))
    arm.addCurve(to: CGPoint(x: 638, y: 566), control1: CGPoint(x: sx - 4, y: sy + 76), control2: CGPoint(x: 608, y: 506))
    arm.addLine(to: CGPoint(x: 568, y: 566))
    arm.addCurve(to: CGPoint(x: sx + 42, y: sy + 8), control1: CGPoint(x: 546, y: 524), control2: CGPoint(x: sx + 44, y: sy + 64))
    arm.closeSubpath()
    shape(arm, coat, width: outerLine)
    cel(arm, poly([(540, 420), (650, 420), (650, 524), (540, 524)]), coatHighlight)
    cel(arm, poly([(530, 514), (650, 514), (650, 584), (530, 584)]), ink)

    let forearm = poly([(632, 572), (564, 580), (534, 486), (602, 458)])
    shape(forearm, coat, width: innerLine)
    cel(forearm, poly([(564, 456), (632, 456), (632, 524), (564, 524)]), coatHighlight)
    cel(forearm, poly([(524, 532), (640, 532), (640, 586), (524, 586)]), ink)

    // Shirt cuff
    let cuff = poly([(602, 458), (534, 486), (526, 518), (600, 498)])
    shape(cuff, shirt, width: innerLine)
    cel(cuff, poly([(526, 498), (600, 484), (600, 506), (526, 518)]), shirtShade)

    // Gloved hand: a white glove laid flat on the chest, fingers together with finger lines and visible thumb
    let glove = CGMutablePath()
    glove.move(to: CGPoint(x: 556, y: 472))
    glove.addLine(to: CGPoint(x: 528, y: 442))
    glove.addLine(to: CGPoint(x: 486, y: 400))
    glove.addQuadCurve(to: CGPoint(x: 498, y: 382), control: CGPoint(x: 486, y: 388))
    glove.addLine(to: CGPoint(x: 524, y: 408))
    glove.addLine(to: CGPoint(x: 538, y: 384))
    glove.addQuadCurve(to: CGPoint(x: 548, y: 394), control: CGPoint(x: 546, y: 384))
    glove.addCurve(to: CGPoint(x: 578, y: 446), control1: CGPoint(x: 556, y: 412), control2: CGPoint(x: 568, y: 428))
    glove.closeSubpath()
    shape(glove, shirt, width: outerLine)
    cel(glove, poly([(520, 420), (578, 446), (556, 476), (510, 446)]), shirtShade)

    // Short finger lines
    let finger1 = CGMutablePath()
    finger1.move(to: CGPoint(x: 495, y: 394)); finger1.addLine(to: CGPoint(x: 512, y: 412))
    stroke(finger1, ink, 4.5)

    let finger2 = CGMutablePath()
    finger2.move(to: CGPoint(x: 491, y: 402)); finger2.addLine(to: CGPoint(x: 507, y: 420))
    stroke(finger2, ink, 4.5)

    let finger3 = CGMutablePath()
    finger3.move(to: CGPoint(x: 488, y: 410)); finger3.addLine(to: CGPoint(x: 502, y: 426))
    stroke(finger3, ink, 4.5)

    // Thumb crease line
    let thumbLine = CGMutablePath()
    thumbLine.move(to: CGPoint(x: 524, y: 408)); thumbLine.addLine(to: CGPoint(x: 536, y: 422))
    stroke(thumbLine, ink, 4)

    // Wing collar and bow tie (noir black tie)
    let collar = poly([(584, 354), (642, 330), (672, 378), (612, 404)])
    shape(collar, shirt, width: outerLine)
    cel(collar, poly([(584, 376), (642, 352), (672, 404), (612, 404)]), shirtShade)

    let tie = CGMutablePath()
    tie.move(to: CGPoint(x: 636, y: 388))
    tie.addLine(to: CGPoint(x: 586, y: 364)); tie.addLine(to: CGPoint(x: 582, y: 414)); tie.closeSubpath()
    tie.move(to: CGPoint(x: 636, y: 388))
    tie.addLine(to: CGPoint(x: 690, y: 372)); tie.addLine(to: CGPoint(x: 686, y: 428)); tie.closeSubpath()
    shape(tie, ink, width: outerLine)
    shape(oval(636, 392, 14, 14), coat, width: innerLine)
    let tieSheen = CGMutablePath()
    tieSheen.move(to: CGPoint(x: 598, y: 380)); tieSheen.addLine(to: CGPoint(x: 624, y: 388))
    stroke(tieSheen, coatHighlight, 4)

    // Head: tipped forward, graphic superhero lighting with clear profile features
    ctx.saveGState()
    ctx.translateBy(x: 646, y: 274)
    ctx.rotate(by: 0.48)

    let ear = oval(-12, 18, 18, 28)
    let face = CGMutablePath()
    face.move(to: CGPoint(x: 52, y: -62))
    face.addCurve(to: CGPoint(x: 74, y: -8), control1: CGPoint(x: 64, y: -45), control2: CGPoint(x: 72, y: -25))
    face.addLine(to: CGPoint(x: 70, y: -2))
    face.addLine(to: CGPoint(x: 108, y: 22))
    face.addQuadCurve(to: CGPoint(x: 78, y: 34), control: CGPoint(x: 98, y: 36))
    face.addLine(to: CGPoint(x: 76, y: 48))
    face.addLine(to: CGPoint(x: 70, y: 54))
    face.addQuadCurve(to: CGPoint(x: 82, y: 72), control: CGPoint(x: 80, y: 58))
    face.addQuadCurve(to: CGPoint(x: 62, y: 92), control: CGPoint(x: 80, y: 88))
    face.addLine(to: CGPoint(x: 14, y: 88))
    face.addLine(to: CGPoint(x: -24, y: 94))
    face.addLine(to: CGPoint(x: -64, y: 40))
    face.addLine(to: CGPoint(x: -64, y: -55))
    face.closeSubpath()

    shape(face, skin, width: outerLine)

    // Narrow hard shadow along the back of the jaw and under the cheekbone (no beard patch)
    let jawShadow = poly([(-24, 94), (14, 88), (40, 82), (18, 72), (-18, 76)])
    cel(face, jawShadow, skinShade)
    let cheekShadow = poly([(12, 28), (44, 26), (36, 36), (10, 34)])
    cel(face, cheekShadow, skinShade)

    shape(ear, skin, width: innerLine)
    let earInner = CGMutablePath()
    earInner.move(to: CGPoint(x: -12, y: 6)); earInner.addQuadCurve(to: CGPoint(x: -12, y: 28), control: CGPoint(x: -4, y: 17))
    stroke(earInner, skinShade, 4)

    // Swept-back grey cap over the top and back of the head only
    let hairCap = CGMutablePath()
    hairCap.move(to: CGPoint(x: 58, y: -58))
    hairCap.addCurve(to: CGPoint(x: -22, y: -108), control1: CGPoint(x: 48, y: -94), control2: CGPoint(x: 14, y: -106))
    hairCap.addCurve(to: CGPoint(x: -84, y: -10), control1: CGPoint(x: -68, y: -102), control2: CGPoint(x: -92, y: -58))
    hairCap.addCurve(to: CGPoint(x: -56, y: 54), control1: CGPoint(x: -78, y: 18), control2: CGPoint(x: -72, y: 40))
    hairCap.addLine(to: CGPoint(x: -36, y: 22))
    hairCap.addQuadCurve(to: CGPoint(x: 6, y: -24), control: CGPoint(x: -28, y: -18))
    hairCap.addQuadCurve(to: CGPoint(x: 58, y: -58), control: CGPoint(x: 38, y: -22))
    hairCap.closeSubpath()

    shape(hairCap, hair, width: outerLine)
    cel(hairCap, poly([(-100, -6), (-16, 20), (-46, 70), (-100, 70)]), hairShade)
    let hairSpotBlack = CGMutablePath()
    hairSpotBlack.move(to: CGPoint(x: -84, y: -8))
    hairSpotBlack.addLine(to: CGPoint(x: -56, y: 54))
    hairSpotBlack.addLine(to: CGPoint(x: -38, y: 22))
    hairSpotBlack.addLine(to: CGPoint(x: -64, y: 14))
    hairSpotBlack.closeSubpath()
    fill(hairSpotBlack, ink)

    // Cold rim light along the back of the head
    let headRim = CGMutablePath()
    headRim.move(to: CGPoint(x: -52, y: 48))
    headRim.addCurve(to: CGPoint(x: -82, y: -8), control1: CGPoint(x: -72, y: 32), control2: CGPoint(x: -88, y: 16))
    headRim.addCurve(to: CGPoint(x: -22, y: -106), control1: CGPoint(x: -90, y: -58), control2: CGPoint(x: -66, y: -100))
    headRim.addCurve(to: CGPoint(x: 40, y: -82), control1: CGPoint(x: -2, y: -110), control2: CGPoint(x: 24, y: -96))
    stroke(headRim, rimLight, 5)

    // Facial features: confident, unflappable, sharp comic inking
    let eye = CGMutablePath()
    eye.move(to: CGPoint(x: 36, y: -4))
    eye.addQuadCurve(to: CGPoint(x: 70, y: -2), control: CGPoint(x: 53, y: 14))
    stroke(eye, ink, 9)

    let browLine = CGMutablePath()
    browLine.move(to: CGPoint(x: 28, y: -22))
    browLine.addQuadCurve(to: CGPoint(x: 74, y: -23), control: CGPoint(x: 52, y: -36))
    stroke(browLine, ink, 11)

    // Grey moustache
    let stache = CGMutablePath()
    stache.move(to: CGPoint(x: 52, y: 40))
    stache.addQuadCurve(to: CGPoint(x: 98, y: 40), control: CGPoint(x: 74, y: 26))
    stache.addQuadCurve(to: CGPoint(x: 88, y: 58), control: CGPoint(x: 104, y: 56))
    stache.addQuadCurve(to: CGPoint(x: 52, y: 40), control: CGPoint(x: 68, y: 56))
    stache.closeSubpath()
    shape(stache, hair, width: innerLine)
    cel(stache, poly([(52, 48), (104, 48), (104, 62), (52, 62)]), hairShade)

    let smile = CGMutablePath()
    smile.move(to: CGPoint(x: 54, y: 64))
    smile.addQuadCurve(to: CGPoint(x: 74, y: 64), control: CGPoint(x: 64, y: 72))
    stroke(smile, ink, 6)

    ctx.restoreGState()

    // 3. Thin cold rim light (#8FB3D9) along his back and shoulder on the shadow side
    let bodyRim = CGMutablePath()
    bodyRim.move(to: CGPoint(x: 322, y: 765))
    bodyRim.addLine(to: CGPoint(x: 388, y: 562))
    let p0 = body(0, -90), p1 = body(1, -90)
    bodyRim.addLine(to: CGPoint(x: p0.0, y: p0.1))
    bodyRim.addLine(to: CGPoint(x: p1.0, y: p1.1))
    bodyRim.addArc(center: sh, radius: 92, startAngle: .pi * 1.25, endAngle: .pi * 1.62, clockwise: false)
    stroke(bodyRim, rimLight, 5.5)

    let legRim = CGMutablePath()
    legRim.move(to: CGPoint(x: 400, y: 864))
    legRim.addLine(to: CGPoint(x: 416, y: 600))
    stroke(legRim, rimLight, 4.5)

    ctx.restoreGState()

    // 4. Save as PNG (1024 x 1024, no alpha)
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
