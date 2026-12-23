import CoreGraphics
import CoreText
import Foundation

/// Draws the small floating window: Alfred in his night city, or a piece of the shared screen with his gloved hand on the spot.
/// Drawn on a background thread. The context has its origin at the top left.
enum FloatingPicture {
    static let size = CGSize(width: 480, height: 688)

    static func draw(_ scene: FloatingScene, time: Double, since: Double, in ctx: CGContext, art: (String) -> CGImage?) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: CGRect(origin: .zero, size: size))
        background(ctx)
        if let target = scene.target, target.picture.width > 0, target.picture.height > 0 {
            guide(scene, target, time: time, since: since, in: ctx, art: art)
        } else {
            portrait(scene, time: time, in: ctx, art: art)
            if let text = scene.caption { caption(text, atTop: false, in: ctx) }
        }
    }

    /// The piece of the shared screen that is shown. `spot` is from 0 to 1 (as in the target); the answer is in pixels, top left origin.
    static func crop(spot: CGPoint, of picture: CGSize) -> CGRect {
        guard picture.width > 0, picture.height > 0 else { return .zero }
        var w = picture.width * 0.62
        var h = w * size.height / size.width
        if h > picture.height {
            h = picture.height
            w = h * size.width / size.height
        }
        let x = min(max(spot.x * picture.width - w / 2, 0), picture.width - w)
        let y = min(max(spot.y * picture.height - h / 2, 0), picture.height - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - Him

    private static func portrait(_ scene: FloatingScene, time: Double, in ctx: CGContext, art: (String) -> CGImage?) {
        if let city = art("city") { image(city, in: fill(city, CGRect(origin: .zero, size: size)), ctx) }
        let level = min(max(scene.level, 0), 1)

        if scene.pose == .talking {
            guard let face = art(mouth(level: level, time: time)) ?? art("talk-closed") else { return }
            let breath = CGFloat(sin(time * 1.6))
            let frame = fill(face, CGRect(origin: .zero, size: size).insetBy(dx: -5, dy: -7))
            image(face, in: frame.offsetBy(dx: CGFloat(sin(time * 0.7)) * 2, dy: breath * 2), ctx)
            return
        }

        guard let figure = art(scene.pose.rawValue) else { return }
        let height: CGFloat = 668 + CGFloat(sin(time * 1.6)) * 3
        let width = height * CGFloat(figure.width) / CGFloat(figure.height)
        // The figures stand right of the middle of their pictures, except with the tray.
        let shift: CGFloat = scene.pose == .tray ? 0 : -30
        let x = (size.width - width) / 2 + shift + CGFloat(sin(time * 0.7)) * 3
        let frame = CGRect(x: x, y: size.height - 8 - height, width: width, height: height)

        if scene.pose == .listening {
            let head = CGPoint(x: frame.minX + width * 0.6, y: frame.minY + height * 0.09)
            glow(at: head, radius: 110 + CGFloat(level) * 130, color: rgb(1, 0.76, 0.38, 0.5 + 0.45 * CGFloat(level)), ctx)
        }
        // His shadow on the floor.
        ctx.setFillColor(rgb(0, 0, 0, 0.45))
        ctx.fillEllipse(in: CGRect(x: frame.minX + width * 0.3, y: size.height - 28, width: width * 0.6, height: 22))
        // A gold rim light keeps the black tail coat clear of the dark city.
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 16, color: rgb(0.83, 0.69, 0.39, 0.75))
        image(figure, in: frame, ctx)
        ctx.restoreGState()
    }

    /// Which close-up: blinking now and then, else the mouth that fits the voice.
    private static func mouth(level: Double, time: Double) -> String {
        if time.truncatingRemainder(dividingBy: 4.1) > 3.96 { return "blink" }
        // No level from the voice: the lips still move, 3.5 openings a second.
        let v = level < 0.02 ? abs(sin(time * .pi * 3.5)) * 0.6 : level
        if v < 0.12 { return "talk-closed" }
        if v < 0.35 { return "talk-small" }
        if v < 0.65 { return "talk-medium" }
        return "talk-wide"
    }

    // MARK: - Guiding

    private static func guide(_ scene: FloatingScene, _ target: FloatingScene.Target, time: Double, since: Double,
                              in ctx: CGContext, art: (String) -> CGImage?) {
        let picture = CGSize(width: target.picture.width, height: target.picture.height)
        let spot = CGPoint(x: min(max(target.spot.x, 0), 1), y: min(max(target.spot.y, 0), 1))
        let piece = crop(spot: spot, of: picture)
        let zoom = size.width / piece.width
        image(target.picture, in: CGRect(x: -piece.minX * zoom, y: -piece.minY * zoom,
                                         width: picture.width * zoom, height: picture.height * zoom), ctx)
        let p = CGPoint(x: (spot.x * picture.width - piece.minX) * zoom, y: (spot.y * picture.height - piece.minY) * zoom)

        let low = p.y > size.height * 0.75
        // The strip is drawn last, so only its height is needed for now.
        let captionHeight = scene.caption.map { caption($0, atTop: low, in: nil) } ?? 0
        ring(at: p, time: time, ctx)
        // The hand comes from the lower right, mirrored where that would push it or its cuff off the canvas.
        let mirrored = p.x > size.width - 170
        let upward = p.y > size.height - 180 - (low ? 0 : captionHeight)
        hand(tip: p, mirrored: mirrored, upward: upward, since: max(since, 0), ctx)
        // Over the sleeve, so it never hides his face or the words.
        badge(scene, at: CGPoint(x: p.x < size.width / 2 ? size.width - 73 : 73, y: low ? size.height - 73 : 73),
              time: time, ctx, art: art)
        if let text = scene.caption { caption(text, atTop: low, in: ctx) }
    }

    private static func ring(at p: CGPoint, time: Double, _ ctx: CGContext) {
        let pulse = CGFloat(sin(time * 3.5))
        let spread = CGFloat(time.truncatingRemainder(dividingBy: 1.6) / 1.6)
        func circle(_ r: CGFloat, _ width: CGFloat, _ color: CGColor) {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(width)
            ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
        glow(at: p, radius: 58, color: rgb(0.95, 0.78, 0.35, 0.35), ctx)
        circle(30 + spread * 26, 3, rgb(0.83, 0.69, 0.39, 0.8 * (1 - spread)))
        circle(30 + pulse * 3, 10, rgb(0.05, 0.06, 0.12, 0.85))
        circle(30 + pulse * 3, 5, rgb(0.93, 0.77, 0.41, 1))
    }

    /// The white glove. Drawn pointing up with the fingertip at (0, 0), then turned so the arm leaves to the lower right.
    private static func hand(tip: CGPoint, mirrored: Bool, upward: Bool, since: Double, _ ctx: CGContext) {
        let arrive = min(since / 0.45, 1)
        var away = CGFloat(pow(1 - arrive, 3)) * 320
        if since > 0.45 {
            let beat = (since - 0.45).truncatingRemainder(dividingBy: 1.6)
            if beat > 1.25 { away += CGFloat(sin((beat - 1.25) / 0.35 * .pi)) * 15 }
        }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: tip.x, y: tip.y)
        ctx.scaleBy(x: mirrored ? -1 : 1, y: upward ? -1 : 1)
        ctx.rotate(by: -40 * .pi / 180)
        ctx.translateBy(x: 0, y: away)
        ctx.setShadow(offset: .zero, blur: 18, color: rgb(0, 0, 0, 0.6))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { ctx.endTransparencyLayer() }
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let ink = rgb(0.06, 0.06, 0.11, 1)
        let white = rgb(0.985, 0.98, 0.965, 1)
        let shade = rgb(0.74, 0.76, 0.83, 1)
        let seam = rgb(0.6, 0.62, 0.69, 1)

        func paint(_ path: CGPath, _ color: CGColor) {
            ctx.addPath(path)
            ctx.setFillColor(color)
            ctx.fillPath()
        }
        func line(_ path: CGPath, _ color: CGColor, _ width: CGFloat) {
            ctx.addPath(path)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(width)
            ctx.strokePath()
        }
        /// A part of the glove: white, grey on its far side, inked. An open outline melts into the part below.
        func part(_ outline: CGPath, shadow: CGPath?) {
            paint(outline, white)
            if let shadow {
                ctx.saveGState()
                ctx.addPath(outline)
                ctx.clip()
                paint(shadow, shade)
                ctx.restoreGState()
            }
            line(outline, ink, 4)
        }

        // Black sleeve. It fades out below the cuff, or it would hide too much of the screen.
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        let sleeve = path { s in
            s.move(to: pt(-35, 180))
            s.addCurve(to: pt(-70, 700), control1: pt(-48, 270), control2: pt(-62, 500))
            s.addLine(to: pt(84, 700))
            s.addCurve(to: pt(39, 180), control1: pt(70, 500), control2: pt(54, 270))
            s.closeSubpath()
        }
        paint(sleeve, rgb(0.05, 0.05, 0.08, 1))
        line(sleeve, rgb(0.34, 0.39, 0.56, 1), 7)
        line(sleeve, ink, 4)
        line(path { s in
            s.move(to: pt(20, 200))
            s.addCurve(to: pt(42, 500), control1: pt(30, 290), control2: pt(38, 400))
        }, rgb(0.24, 0.27, 0.4, 1), 5)
        if let fade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [rgb(0, 0, 0, 0), rgb(0, 0, 0, 1)] as CFArray, locations: [0, 1]) {
            ctx.setBlendMode(.destinationOut)
            ctx.drawLinearGradient(fade, start: pt(0, 215), end: pt(0, 330), options: [.drawsAfterEndLocation])
        }
        ctx.endTransparencyLayer()
        ctx.setBlendMode(.normal)

        // Index finger and back of the hand, one shape.
        let palm = path { s in
            s.move(to: pt(-14, 17))
            s.addCurve(to: pt(1, 0), control1: pt(-14, 6), control2: pt(-8, 0))
            s.addCurve(to: pt(15, 17), control1: pt(10, 0), control2: pt(15, 7))
            s.addCurve(to: pt(17, 68), control1: pt(14, 34), control2: pt(17, 50))
            s.addCurve(to: pt(52, 100), control1: pt(28, 82), control2: pt(48, 84))
            s.addCurve(to: pt(30, 152), control1: pt(56, 120), control2: pt(34, 136))
            s.addLine(to: pt(-25, 152))
            s.addCurve(to: pt(-30, 98), control1: pt(-27, 134), control2: pt(-32, 118))
            s.addCurve(to: pt(-15, 64), control1: pt(-28, 82), control2: pt(-17, 76))
            s.addCurve(to: pt(-14, 17), control1: pt(-13, 48), control2: pt(-15, 32))
            s.closeSubpath()
        }
        part(palm, shadow: path { s in
            s.move(to: pt(6, 4))
            s.addCurve(to: pt(9, 80), control1: pt(5, 30), control2: pt(7, 60))
            s.addCurve(to: pt(34, 112), control1: pt(12, 98), control2: pt(34, 92))
            s.addCurve(to: pt(10, 160), control1: pt(34, 132), control2: pt(14, 140))
            s.addLine(to: pt(70, 160))
            s.addLine(to: pt(70, 0))
            s.closeSubpath()
        })
        // Creases at the joints of the pointing finger.
        for y: CGFloat in [33, 39] {
            line(path { s in
                s.move(to: pt(-8, y))
                s.addQuadCurve(to: pt(7, y - 1), control: pt(0, y + 3))
            }, seam, 2)
        }

        // Three curled fingers, the little one first so each lies over the next.
        for (x, top, width, bottom): (CGFloat, CGFloat, CGFloat, CGFloat) in [(43, 86, 21, 118), (28, 74, 25, 119), (10, 65, 27, 113)] {
            let r = width / 2
            let finger = path { s in
                // Only the front finger shows its near side all the way down; the others would peek out below it.
                s.move(to: pt(x - r - 1, x == 10 ? bottom : top + r + 8))
                s.addLine(to: pt(x - r, top + r))
                s.addCurve(to: pt(x + r, top + r), control1: pt(x - r, top - r * 0.35), control2: pt(x + r, top - r * 0.35))
                s.addCurve(to: pt(x + r - 4, bottom), control1: pt(x + r + 2, top + r + 14), control2: pt(x + r, bottom - 8))
            }
            part(finger, shadow: path { s in
                s.addRect(CGRect(x: x + r * 0.3, y: top - 8, width: width, height: bottom - top + 12))
            })
        }

        // The three seams on the back of the glove.
        for (from, to): (CGPoint, CGPoint) in [(pt(-10, 113), pt(-7, 140)), (pt(6, 125), pt(5, 143)), (pt(22, 129), pt(18, 143))] {
            line(path { s in
                s.move(to: from)
                s.addQuadCurve(to: to, control: pt((from.x + to.x) / 2 + 2, (from.y + to.y) / 2))
            }, seam, 3)
        }

        // Thumb, folded along the near side.
        let thumb = path { s in
            s.move(to: pt(-24, 150))
            s.addCurve(to: pt(-46, 100), control1: pt(-34, 132), control2: pt(-48, 120))
            s.addCurve(to: pt(-33, 63), control1: pt(-45, 86), control2: pt(-42, 66))
            s.addCurve(to: pt(-23, 80), control1: pt(-24, 60), control2: pt(-20, 70))
            s.addCurve(to: pt(-17, 116), control1: pt(-28, 96), control2: pt(-27, 106))
        }
        part(thumb, shadow: path { s in
            s.move(to: pt(-24, 66))
            s.addCurve(to: pt(-14, 130), control1: pt(-34, 92), control2: pt(-32, 112))
            s.addLine(to: pt(0, 66))
            s.closeSubpath()
        })

        // White shirt cuff with its gold link.
        let cuff = path { s in
            s.move(to: pt(-31, 148))
            s.addQuadCurve(to: pt(35, 148), control: pt(2, 157))
            s.addLine(to: pt(42, 183))
            s.addQuadCurve(to: pt(-38, 183), control: pt(2, 196))
            s.closeSubpath()
        }
        part(cuff, shadow: path { s in s.addRect(CGRect(x: 18, y: 140, width: 40, height: 60)) })
        let link = CGPath(ellipseIn: CGRect(x: -27, y: 162, width: 15, height: 15), transform: nil)
        paint(link, rgb(0.83, 0.69, 0.39, 1))
        line(link, ink, 3)
        paint(CGPath(ellipseIn: CGRect(x: -23.5, y: 164.5, width: 5, height: 5), transform: nil), rgb(1, 0.93, 0.7, 1))
    }

    /// His talking face in a gold-rimmed round.
    private static func badge(_ scene: FloatingScene, at c: CGPoint, time: Double, _ ctx: CGContext, art: (String) -> CGImage?) {
        let talking = scene.pose == .talking
        let blinking = time.truncatingRemainder(dividingBy: 4.1) > 3.96
        let name = talking ? mouth(level: min(max(scene.level, 0), 1), time: time) : blinking ? "blink" : "talk-closed"
        guard let face = art(name) ?? art("talk-closed") else { return }
        let r: CGFloat = 59
        let round = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 14, color: rgb(0, 0, 0, 0.7))
        ctx.setFillColor(rgb(0.1, 0.17, 0.36, 1))
        ctx.fillEllipse(in: round)
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addEllipse(in: round)
        ctx.clip()
        glow(at: c, radius: r, color: rgb(0.35, 0.48, 0.8, 0.8), ctx)
        // The face sits a little above the middle of the close-up.
        let scale = r * 2 / (CGFloat(face.width) * 0.82)
        image(face, in: CGRect(x: c.x - CGFloat(face.width) * 0.5 * scale, y: c.y - CGFloat(face.height) * 0.43 * scale,
                               width: CGFloat(face.width) * scale, height: CGFloat(face.height) * scale), ctx)
        ctx.restoreGState()
        for (width, color) in [(CGFloat(11), rgb(0.05, 0.06, 0.12, 1)), (5, rgb(0.83, 0.69, 0.39, 1))] {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(width)
            ctx.strokeEllipse(in: round)
        }
    }

    // MARK: - Words

    /// The strip with what to do, two lines at most. Gives back its height.
    /// With no context it only measures.
    @discardableResult
    private static func caption(_ text: String, atTop: Bool, in ctx: CGContext?) -> CGFloat {
        let words = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !words.isEmpty else { return 0 }
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 30, nil)
            ?? CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 30, nil)
        func styled(_ s: String) -> CFAttributedString {
            let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: rgb(1, 1, 1, 1)]
            return CFAttributedStringCreate(nil, s as CFString, attributes as CFDictionary)
        }
        let width = size.width - 40
        let all = styled(words)
        let setter = CTTypesetterCreateWithAttributedString(all)
        let count = CFAttributedStringGetLength(all)
        let first = CTTypesetterSuggestLineBreak(setter, 0, Double(width))
        var lines = [CTTypesetterCreateLine(setter, CFRange(location: 0, length: first))]
        if first < count {
            let rest = CTTypesetterCreateLine(setter, CFRange(location: first, length: count - first))
            lines.append(CTLineCreateTruncatedLine(rest, Double(width), .end, CTLineCreateWithAttributedString(styled("…"))) ?? rest)
        }

        let height = CGFloat(lines.count) * 38 + 30
        guard let ctx else { return height }
        let top = atTop ? 0 : size.height - height
        ctx.setFillColor(rgb(0.04, 0.07, 0.19, 0.88))
        ctx.fill(CGRect(x: 0, y: top, width: size.width, height: height))
        ctx.setFillColor(rgb(0.83, 0.69, 0.39, 1))
        ctx.fill(CGRect(x: 0, y: atTop ? height - 3 : top, width: size.width, height: 3))

        for (i, line) in lines.enumerated() {
            let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
            ctx.saveGState()
            ctx.translateBy(x: (size.width - w) / 2, y: top + 45 + CGFloat(i) * 38)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textMatrix = .identity
            ctx.textPosition = .zero
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
        return height
    }

    // MARK: - Tools

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    private static func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    private static func path(_ build: (CGMutablePath) -> Void) -> CGPath {
        let p = CGMutablePath()
        build(p)
        return p
    }

    private static func background(_ ctx: CGContext) {
        let colors = [rgb(0.04, 0.06, 0.16, 1), rgb(0.1, 0.17, 0.36, 1)] as CFArray
        if let night = CGGradient(colorsSpace: nil, colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(night, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
    }

    private static func glow(at p: CGPoint, radius: CGFloat, color: CGColor, _ ctx: CGContext) {
        guard let clear = color.copy(alpha: 0),
              let gradient = CGGradient(colorsSpace: nil, colors: [color, clear] as CFArray, locations: [0, 1]) else { return }
        ctx.drawRadialGradient(gradient, startCenter: p, startRadius: 0, endCenter: p, endRadius: radius, options: [])
    }

    /// The rect that makes a picture cover `area` without stretching it.
    private static func fill(_ picture: CGImage, _ area: CGRect) -> CGRect {
        let scale = max(area.width / CGFloat(picture.width), area.height / CGFloat(picture.height))
        let w = CGFloat(picture.width) * scale, h = CGFloat(picture.height) * scale
        return CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
    }

    /// CGImages are drawn bottom up, so flip just for this one.
    private static func image(_ picture: CGImage, in frame: CGRect, _ ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: frame.minX, y: frame.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(picture, in: CGRect(origin: .zero, size: frame.size))
        ctx.restoreGState()
    }
}
