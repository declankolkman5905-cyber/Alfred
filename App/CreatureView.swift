import SwiftUI

/// Alfred, full length: an elderly English butler in a black tailcoat, standing on a grey plinth in
/// front of a night city of deco towers under a pale moon. Flat cel shading, clean black outlines.
/// His pose shows the state; his mouth and moustache follow your voice. Poses blend over a moment
/// when the state changes.
struct CreatureView: View {
    var phase: Assistant.Phase
    var level: Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Where the last state change left the butler, so the next pose blends from there.
    @State private var motion: CreatureMotion?

    var body: some View {
        TimelineView(.animation(minimumInterval: phase == .sleeping ? 1.0 / 20 : nil, paused: reduceMotion)) { ctx in
            CreatureDrawing(phase: phase, level: level, time: ctx.date.timeIntervalSinceReferenceDate,
                            motion: motion, still: reduceMotion)
        }
        .aspectRatio(CreaturePainter.width / CreaturePainter.height, contentMode: .fit)
        .frame(maxWidth: CreaturePainter.maxHeight * CreaturePainter.width / CreaturePainter.height,
               maxHeight: CreaturePainter.maxHeight)
        .onChange(of: phase) { old, _ in
            let now = Date().timeIntervalSinceReferenceDate
            motion = (motion ?? CreatureMotion(settledIn: old)).changing(from: old, at: now)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Alfred, your butler")
        .accessibilityValue(phase.rawValue)
    }
}

/// One frame of the butler at a given time, in seconds. Same inputs, same picture.
/// `still` draws the resting pose for the phase, for Reduce Motion.
struct CreatureDrawing: View {
    var phase: Assistant.Phase
    var level: Float
    var time: Double
    var motion: CreatureMotion? = nil
    var still = false

    var body: some View {
        let painter = CreaturePainter(phase: phase, level: CGFloat(min(max(level, 0), 1)), time: time,
                                      motion: motion ?? CreatureMotion(settledIn: phase), still: still)
        Canvas { ctx, size in
            let s = min(size.width / CreaturePainter.width, size.height / CreaturePainter.height)
            ctx.translateBy(x: (size.width - CreaturePainter.width * s) / 2, y: (size.height - CreaturePainter.height * s) / 2)
            ctx.scaleBy(x: s, y: s)
            painter.paint(&ctx)
        }
        .saturation(1 - 0.25 * painter.pose.sleepy)
        .opacity(1 - 0.12 * painter.pose.sleepy)
    }
}

/// Everything about the butler's pose that eases from one state to the next.
struct CreaturePose {
    var tilt: Double = 0        // head, degrees clockwise
    var lift: Double = 0        // head, points up; negative bows it
    var bow: Double = 0         // 1 tips the face down: the features drop a little
    var eyeOpen: Double = 1     // 1 open, 0 closed
    var browLift: Double = 0    // both brows, points up
    var browRaise: Double = 0   // his left brow only (on the viewer's right), points up
    var lookX: Double = 0       // -1 to his right (the viewer's left), 1 to his left
    var lookY: Double = 0       // -1 up, 1 down
    var sleepy: Double = 0      // 1 asleep: dimmer, paler, breathing slowly
    var talk: Double = 0        // how far the mouth may open
    var spectacles: Double = 0  // half-moon spectacles, faded in while thinking
    var glow: Double = 0        // the slow rings of thought around his head
    var yaw: Double = 1         // 1 turned three-quarters to the viewer's left, 0 facing the viewer
    var lean: Double = 0        // upper body, degrees forward (a bow)
    var handUp: Double = 0      // 0 hand at the chest, 1 hand at the chin
    var earCup: Double = 0      // 1 brings the raised hand to his ear while listening
    var gesture: Double = 0     // the raised hand opens a little
    var rim: Double = 0         // soft blue rim light round the coat

    /// How fast each state's motion runs; it scales the phase clock, never the wall clock.
    static func speed(_ phase: Assistant.Phase) -> Double {
        switch phase {
        case .sleeping: return 0.45
        case .thinking: return 0.6
        case .speaking: return 1.2
        default: return 1
        }
    }

    /// The pose a state settles into; `clock` is the phase clock, so oscillations never jump.
    init(_ phase: Assistant.Phase, clock c: Double) {
        switch phase {
        case .sleeping:
            tilt = -4; lift = -7; bow = 1; eyeOpen = 0; sleepy = 1; lean = 3.0
        case .listening:
            tilt = 2.0 + sin(c * 0.7) * 0.8; lift = 1.5 + sin(c * 0.9) * 0.5
            browLift = 1.4; yaw = 0.05; rim = 1; handUp = 0.95; earCup = 1; gesture = 0.25
        case .heard:
            tilt = 0.5; lift = -2.0; bow = 0.3; browLift = 4.0; browRaise = 2.5; yaw = 0.2; lean = 2.5
        case .reading:
            tilt = -2.5 + sin(c * 0.9) * 0.8; lift = -1.5; browRaise = 4
            lookX = sin(c * 1.1) * 0.55; lookY = 0.35; yaw = 0.25
            spectacles = 0.9; glow = 0.35; handUp = 0.85; gesture = 0.1; rim = 0.45
        case .thinking:
            tilt = -3 + sin(c * 0.8) * 1.0; lift = -1.0; browLift = -0.5; browRaise = 6; lookX = 0.8; lookY = -0.9
            spectacles = 1; glow = 1; handUp = 1.0; gesture = 0.2
        case .preparing:
            tilt = -1.5 + sin(c * 0.7) * 0.6; lift = 0.5; browLift = 1; browRaise = 4
            lookX = 0.55; lookY = 0.15; handUp = 0.7; gesture = 0.18; glow = 0.25; rim = 0.65
        case .approving:
            tilt = 0.8; lift = 0.5; browLift = 3.5; yaw = 0.15; lean = 1
            handUp = 0.35; gesture = 1; rim = 1; glow = 0.55
        case .executing:
            tilt = sin(c * 1.1) * 1.2; lift = 1.3; browLift = 1.8; yaw = 0.05; lean = 1.5
            handUp = 0.4; gesture = 0.85; rim = 1; glow = 0.3
        case .speaking:
            tilt = sin(c * 1.5) * 2.2; lift = sin(c * 2.0) * 1.2; talk = 1; browLift = 1.5; yaw = 0.4
            gesture = 0.6 + 0.4 * sin(c * 2.5); handUp = 0.3
        }
    }

    func blended(from a: CreaturePose, by t: Double) -> CreaturePose {
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
        var p = self
        p.tilt = mix(a.tilt, tilt); p.lift = mix(a.lift, lift); p.bow = mix(a.bow, bow)
        p.eyeOpen = mix(a.eyeOpen, eyeOpen); p.browLift = mix(a.browLift, browLift); p.browRaise = mix(a.browRaise, browRaise)
        p.lookX = mix(a.lookX, lookX); p.lookY = mix(a.lookY, lookY); p.sleepy = mix(a.sleepy, sleepy)
        p.talk = mix(a.talk, talk); p.spectacles = mix(a.spectacles, spectacles); p.glow = mix(a.glow, glow)
        p.yaw = mix(a.yaw, yaw); p.lean = mix(a.lean, lean); p.handUp = mix(a.handUp, handUp)
        p.earCup = mix(a.earCup, earCup); p.gesture = mix(a.gesture, gesture); p.rim = mix(a.rim, rim)
        return p
    }
}

/// What the butler remembers about his last state change.
struct CreatureMotion {
    static let blend = 0.3 // seconds
    var from: Assistant.Phase
    var changedAt: Double
    /// The phase clock's value at the change. The clock runs on from there at the new state's speed.
    var clockAtChange: Double
    /// The pose at the moment of the change.
    var pose: CreaturePose

    /// A butler who has been in `phase` for a long time.
    init(settledIn phase: Assistant.Phase) {
        from = phase; changedAt = 0; clockAtChange = 0; pose = CreaturePose(phase, clock: 0)
    }

    func clock(in phase: Assistant.Phase, at time: Double) -> Double {
        clockAtChange + (time - changedAt) * CreaturePose.speed(phase)
    }

    /// 0 at the change, easing to 1 after `blend` seconds.
    func progress(at time: Double) -> Double {
        let t = min(1, max(0, (time - changedAt) / Self.blend))
        return t * t * (3 - 2 * t)
    }

    func pose(in phase: Assistant.Phase, at time: Double) -> CreaturePose {
        CreaturePose(phase, clock: clock(in: phase, at: time)).blended(from: pose, by: progress(at: time))
    }

    /// The motion after leaving `old` at `time`: it starts from wherever `old` had got to.
    func changing(from old: Assistant.Phase, at time: Double) -> CreatureMotion {
        var m = self
        m.pose = pose(in: old, at: time)
        m.clockAtChange = clock(in: old, at: time)
        m.from = old
        m.changedAt = time
        return m
    }
}


/// Draws the butler on a 418×732 canvas (the proportions of a tall portrait).
private struct CreaturePainter {
    static let width: CGFloat = 418
    static let height: CGFloat = 732
    /// The tallest he is drawn in the HUD, in points.
    static let maxHeight: CGFloat = 320

    let phase: Assistant.Phase
    let level: CGFloat
    let time: Double
    let clock: Double
    let pose: CreaturePose
    let arrival: Double
    let previous: Assistant.Phase
    let since: Double
    let still: Bool

    init(phase: Assistant.Phase, level: CGFloat, time: Double, motion: CreatureMotion, still: Bool) {
        self.phase = phase
        self.level = level
        self.still = still
        if still {
            self.time = 0
            self.clock = 0
            self.arrival = 1
            self.previous = phase
            self.since = 10
            self.pose = CreaturePose(phase, clock: 0)
        } else {
            self.time = time
            self.clock = motion.clock(in: phase, at: time)
            self.arrival = motion.progress(at: time)
            self.previous = motion.from
            self.since = time - motion.changedAt
            self.pose = motion.pose(in: phase, at: time)
        }
    }

    /// Head space is the old 280-point head drawing: its neck joint sits at (140, 192).
    private let neckJoint = CGPoint(x: 140, y: 192)
    /// Where that joint lands on the body, and the head's size on it.
    private let neckAt = CGPoint(x: 204, y: 153)
    private let headScale: CGFloat = 0.49
    private let hip = CGPoint(x: 214, y: 340)

    private func lineStyle(_ width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
    }

    /// 0 to 1 and back over the small bow of "Yes?".
    private var bowPulse: CGFloat {
        guard phase == .heard else { return 0 }
        if still { return 0.8 }
        let t = min(1, max(0, (since - 0.1) / 0.6))
        return CGFloat(sin(t * .pi))
    }

    private var glint: Double {
        guard phase == .heard else { return 0 }
        if still { return 0.7 }
        let t = min(1, max(0, (since - 0.1) / 0.8))
        return sin(t * .pi)
    }

    private var mouthOpen: CGFloat {
        let voiceFactor = CGFloat(min(max(level, 0), 1))
        let chatter = still ? 0.4 : 0.05 + 0.95 * abs(CGFloat(sin(time * 14)))
        let activeLevel = voiceFactor > 0.02 ? voiceFactor : chatter
        return CGFloat(pose.talk) * activeLevel
    }

    func paint(_ ctx: inout GraphicsContext) {
        // 1. The night city: gradient sky, a pale moon, deco towers with lit windows, black ground, grain
        ctx.fill(Figure.panel, with: .color(Palette.panelEdge))
        var page = ctx
        page.clip(to: Figure.panel)
        page.fill(
            Figure.panel,
            with: .linearGradient(Figure.sky, startPoint: CGPoint(x: 210, y: 8), endPoint: CGPoint(x: 210, y: 520))
        )
        page.fill(
            Path(ellipseIn: Figure.circle(Figure.moon, 62)),
            with: .radialGradient(
                Gradient(colors: [Palette.moonGlow.opacity(0.28), Palette.moonGlow.opacity(0)]),
                center: Figure.moon, startRadius: 24, endRadius: 62
            )
        )
        drawTeaCrest(page)
        page.fill(Figure.deepTowers, with: .color(Palette.towerDeep))
        page.fill(Figure.farTowers, with: .color(Palette.towerFar))
        page.fill(Figure.farWindows, with: .color(Palette.windowFar))
        page.fill(Figure.nearTowers, with: .color(Palette.towerNear))
        page.fill(Figure.nearWindows, with: .color(Palette.windowNear))
        // A few windows go dark while he stands by.
        var flicker = page
        flicker.opacity = 1 - pose.sleepy * 0.9
        flicker.fill(Figure.farWindowsDim, with: .color(Palette.windowFar))
        flicker.fill(Figure.nearWindowsDim, with: .color(Palette.windowNear))
        page.fill(Figure.ground, with: .color(Palette.ground))
        // film grain sits on the scene only, not on the figure
        page.fill(Figure.grain, with: .color(Palette.grain))

        // State auras & thought effects
        if arrival < 1 { drawAura(page, previous, fade: 1 - arrival) }
        drawAura(page, phase, fade: arrival)
        if pose.glow > 0.01 { drawThoughtRings(page) }

        // 2. The figure on his plinth, a little larger than the page so he fills it
        var fig = page
        fig.translateBy(x: 208, y: Figure.figureTop)
        fig.scaleBy(x: Figure.figureScale, y: Figure.figureScale)
        fig.translateBy(x: -208, y: -Figure.figureTop)
        if pose.rim > 0.01 {
            // listening: a soft blue glow behind him, off the outline
            var glow = page
            glow.opacity = 0.25 * pose.rim
            glow.fill(Path(ellipseIn: CGRect(x: 36, y: 90, width: 344, height: 560)),
                      with: .radialGradient(Gradient(colors: [Palette.coldRim.opacity(0.55), Palette.coldRim.opacity(0)]),
                                            center: CGPoint(x: 212, y: 340), startRadius: 60, endRadius: 230))
        }
        drawPlinth(fig)
        drawLowerBody(fig)

        var upper = fig
        let breath = CGFloat(sin(clock * 2.2)) * (pose.sleepy > 0.5 ? 0.012 : 0.004)
        upper.translateBy(x: hip.x, y: hip.y)
        upper.rotate(by: .degrees(-(pose.lean + Double(bowPulse) * 5)))
        upper.scaleBy(x: 1, y: 1 + breath)
        upper.translateBy(x: -hip.x, y: -hip.y)
        drawTorso(upper)

        // 3. Head and face, in the old head's own space, scaled onto the neck
        var head = upper
        head.translateBy(x: neckAt.x, y: neckAt.y + (bowPulse * 2 - CGFloat(pose.lift)) * headScale)
        head.rotate(by: .degrees(pose.tilt))
        head.scaleBy(x: headScale * (1 - 0.05 * CGFloat(pose.yaw)), y: headScale)
        head.translateBy(x: -neckJoint.x, y: -neckJoint.y)

        drawNeck(head)
        drawHead(head)
        var features = head
        features.translateBy(x: -5 * CGFloat(pose.yaw), y: CGFloat(pose.bow) * 3)
        drawEye(features, at: Figure.eyes[0], isLitSide: true)
        drawEye(features, at: Figure.eyes[1], isLitSide: false)
        drawBrows(features)
        drawNose(features)
        drawMouth(features)
        drawHairFront(head)
        if pose.spectacles > 0.01 { drawSpectacles(features) }

        drawTie(upper)
        drawRaisedArm(upper)

        // Cues
        if phase == .sleeping {
            var z = page
            z.opacity = arrival
            drawSleepyZ(z)
        }
        drawSparkle(page)

        // Panel edge: one plain ink line, no frame
        ctx.stroke(Figure.panel, with: .color(Palette.ink), style: lineStyle(4))

        if phase == .speaking { drawSpeechTail(ctx) }
    }

    // MARK: - State Cues & Ambient Effects

    /// Original Alfred insignia: a quiet teacup-and-A monogram, not a borrowed superhero mark.
    private func drawTeaCrest(_ ctx: GraphicsContext) {
        let c = Figure.moon
        let medallion = Path(ellipseIn: Figure.circle(c, 27))
        ctx.fill(medallion, with: .color(Palette.panelEdge))
        ctx.stroke(medallion, with: .color(Palette.coldRim), style: lineStyle(2.3))

        var cup = Path()
        cup.move(to: CGPoint(x: c.x - 9, y: c.y - 5))
        cup.addLine(to: CGPoint(x: c.x + 8, y: c.y - 5))
        cup.addQuadCurve(to: CGPoint(x: c.x + 5, y: c.y + 6), control: CGPoint(x: c.x + 8, y: c.y + 4))
        cup.addQuadCurve(to: CGPoint(x: c.x - 6, y: c.y + 6), control: CGPoint(x: c.x, y: c.y + 9))
        cup.addQuadCurve(to: CGPoint(x: c.x - 9, y: c.y - 5), control: CGPoint(x: c.x - 8, y: c.y + 3))
        ctx.stroke(cup, with: .color(Palette.moon), style: lineStyle(2.4))

        var handle = Path()
        handle.move(to: CGPoint(x: c.x + 7, y: c.y - 3))
        handle.addCurve(to: CGPoint(x: c.x + 7, y: c.y + 4), control1: CGPoint(x: c.x + 17, y: c.y - 4), control2: CGPoint(x: c.x + 17, y: c.y + 5))
        ctx.stroke(handle, with: .color(Palette.moon), style: lineStyle(2.2))

        var saucer = Path()
        saucer.move(to: CGPoint(x: c.x - 12, y: c.y + 10))
        saucer.addQuadCurve(to: CGPoint(x: c.x + 12, y: c.y + 10), control: CGPoint(x: c.x, y: c.y + 14))
        ctx.stroke(saucer, with: .color(Palette.coldRim), style: lineStyle(2.2))

        var steam = Path()
        steam.move(to: CGPoint(x: c.x - 5, y: c.y - 9))
        steam.addCurve(to: CGPoint(x: c.x - 4, y: c.y - 17), control1: CGPoint(x: c.x - 10, y: c.y - 13), control2: CGPoint(x: c.x - 1, y: c.y - 14))
        steam.move(to: CGPoint(x: c.x + 2, y: c.y - 9))
        steam.addCurve(to: CGPoint(x: c.x + 4, y: c.y - 17), control1: CGPoint(x: c.x - 1, y: c.y - 13), control2: CGPoint(x: c.x + 8, y: c.y - 14))
        ctx.stroke(steam, with: .color(Palette.shine), style: lineStyle(1.8))

        // A small, original A monogram on the cup bowl.
        var monogram = Path()
        monogram.move(to: CGPoint(x: c.x - 2.5, y: c.y + 4))
        monogram.addLine(to: CGPoint(x: c.x, y: c.y - 1))
        monogram.addLine(to: CGPoint(x: c.x + 2.5, y: c.y + 4))
        monogram.move(to: CGPoint(x: c.x - 1.3, y: c.y + 1.5))
        monogram.addLine(to: CGPoint(x: c.x + 1.3, y: c.y + 1.5))
        ctx.stroke(monogram, with: .color(Palette.coldRim), style: lineStyle(1.2))
    }

    private func drawAura(_ ctx: GraphicsContext, _ p: Assistant.Phase, fade: Double) {
        let strength: Double
        switch p {
        case .sleeping: strength = 0.08
        case .thinking: strength = 0.32 + 0.08 * sin(clock * 1.2)
        default: strength = 0.22 + Double(level) * 0.22
        }
        let radius = 250 + level * 30
        let center = CGPoint(x: 212, y: 300)
        var aura = ctx
        aura.opacity = strength * fade
        aura.fill(
            Path(ellipseIn: Figure.circle(center, radius)),
            with: .radialGradient(Figure.aura(p), center: center, startRadius: 40, endRadius: radius)
        )
    }

    private func drawThoughtRings(_ ctx: GraphicsContext) {
        let center = CGPoint(x: 204, y: 112)
        for i in 0..<3 {
            let f = fract(clock * 0.25 + Double(i) / 3.0)
            let r = 62 + CGFloat(f) * 100
            ctx.stroke(
                Path(ellipseIn: Figure.circle(center, r)),
                with: .color(Theme.thinking.opacity(0.85 * sin(f * .pi) * pose.glow)),
                style: lineStyle(3.4)
            )
        }
    }

    /// The "Yes?" sparkle beside his head.
    private func drawSparkle(_ ctx: GraphicsContext) {
        let g = glint
        guard g > 0.01 else { return }
        for (x, y, k) in [(CGFloat(268), CGFloat(92), CGFloat(1)), (CGFloat(286), CGFloat(138), CGFloat(0.55))] {
            var star = ctx
            star.opacity = g
            star.translateBy(x: x, y: y)
            star.scaleBy(x: (8 + 16 * g) * k, y: (8 + 16 * g) * k)
            star.fill(Figure.sparkle, with: .color(Palette.shine))
            star.stroke(Figure.sparkle, with: .color(Theme.accent), style: lineStyle(0.12))
        }
    }

    private func drawSpeechTail(_ ctx: GraphicsContext) {
        var c = ctx
        c.opacity = arrival
        let len = 14 + level * 6
        var tail = Path()
        tail.move(to: CGPoint(x: 250, y: Figure.panelBottom - 1))
        tail.addLine(to: CGPoint(x: 234, y: Figure.panelBottom + len))
        tail.addLine(to: CGPoint(x: 286, y: Figure.panelBottom - 1))
        tail.closeSubpath()
        c.fill(tail, with: .color(Palette.panelEdge))
        var edge = Path()
        edge.move(to: CGPoint(x: 250, y: Figure.panelBottom))
        edge.addLine(to: CGPoint(x: 234, y: Figure.panelBottom + len))
        edge.addLine(to: CGPoint(x: 286, y: Figure.panelBottom))
        c.stroke(edge, with: .color(Palette.ink), style: lineStyle(6.5))
    }

    private func drawSleepyZ(_ ctx: GraphicsContext) {
        for i in 0..<2 {
            let p = fract(time * 0.16 + Double(i) / 2.0)
            var z = ctx
            z.opacity = sin(p * .pi) * 0.95
            z.translateBy(x: 250 + CGFloat(p) * 24, y: 98 - CGFloat(p) * 44)
            z.scaleBy(x: 14 + CGFloat(p) * 8, y: 14 + CGFloat(p) * 8)
            z.stroke(Figure.zGlyph, with: .color(Palette.coldRim), style: lineStyle(0.3))
            z.stroke(Figure.zGlyph, with: .color(Palette.ink), style: lineStyle(0.16))
        }
    }

    private func fract(_ x: Double) -> Double { x - floor(x) }

    // MARK: - Plinth, legs and shoes

    private func drawPlinth(_ ctx: GraphicsContext) {
        // one continuous side band, darker toward its foot; a plain lit top, no engraving
        ctx.fill(Figure.plinthSide, with: .linearGradient(
            Gradient(colors: [Palette.plinthSide, Palette.plinthSideShade]),
            startPoint: CGPoint(x: 0, y: Figure.plinthCentre.y), endPoint: CGPoint(x: 0, y: Figure.plinthCentre.y + 62)))
        ctx.stroke(Figure.plinthSide, with: .color(Palette.ink), style: lineStyle(4))
        ctx.fill(Figure.plinthTop, with: .radialGradient(
            Gradient(colors: [Palette.plinthLit, Palette.plinthTop]),
            center: Figure.plinthCentre, startRadius: 30, endRadius: 150))
        var t = ctx
        t.clip(to: Figure.plinthTop)
        t.fill(Figure.plinthGrain, with: .color(Palette.plinthGrain))
        ctx.stroke(Figure.plinthTop, with: .color(Palette.ink), style: lineStyle(4))
        // soft shadows under the shoes
        for e in Figure.shoeShadows {
            ctx.fill(Path(ellipseIn: e), with: .color(Palette.contactShadow.opacity(0.6)))
        }
    }

    private func drawLowerBody(_ ctx: GraphicsContext) {
        // split coat tails behind the legs
        // the legs and tails are drawn a little long: stretched down from the hips
        var long = ctx
        long.translateBy(x: 0, y: 300)
        long.scaleBy(x: 1, y: Figure.legStretch)
        long.translateBy(x: 0, y: -300)
        long.fill(Figure.tails, with: .color(Palette.coat))
        long.stroke(Figure.tails, with: .color(Palette.ink), style: lineStyle(3.4))
        long.stroke(Figure.tailEdge, with: .color(Palette.coatHighlight.opacity(0.8)), style: lineStyle(1.6))
        // slim pointed oxfords, under the trouser hems
        for (shoe, shine) in zip(Figure.shoes, Figure.shoeShines) {
            ctx.fill(shoe, with: .color(Palette.shoe))
            ctx.stroke(shoe, with: .color(Palette.ink), style: lineStyle(3))
            ctx.stroke(shine, with: .color(Palette.shoeShine), style: lineStyle(2.2))
        }
        // trousers: the back leg in shade, the weight-bearing front leg lit, one crease on it
        for (leg, shadow) in [(Figure.legLeft, true), (Figure.legRight, false)] {
            long.fill(leg, with: .color(shadow ? Palette.trouserShadow : Palette.trouser))
            long.stroke(leg, with: .color(Palette.ink), style: lineStyle(3.4))
        }
        long.stroke(Figure.legCrease, with: .color(Palette.creaseLine), style: lineStyle(1.8))
    }

    // MARK: - Torso

    private func drawTorso(_ ctx: GraphicsContext) {
        // coat, with its front cut away over the waistcoat
        ctx.fill(Figure.coat, with: .color(Palette.coat))
        var shade = ctx
        shade.clip(to: Figure.coat)
        shade.fill(Figure.coatShade, with: .color(Palette.clothShadow))
        ctx.stroke(Figure.coat, with: .color(Palette.ink), style: lineStyle(4))
        let rimMix = 0.75 + 0.25 * pose.rim
        ctx.stroke(Figure.coatLitEdge, with: .color(Palette.coatHighlight.opacity(rimMix)), style: lineStyle(2.2))
        ctx.stroke(Figure.frontEdgeRight, with: .color(Palette.ink), style: lineStyle(2.6))

        // the hanging arm (his left): sleeve, white cuff, loosely closed hand
        ctx.fill(Figure.cuffRight, with: .color(Palette.cuff))
        ctx.stroke(Figure.cuffRight, with: .color(Palette.ink), style: lineStyle(2.4))
        ctx.fill(Figure.armHang, with: .color(Palette.coat))
        ctx.stroke(Figure.armHang, with: .color(Palette.ink), style: lineStyle(3.6))
        ctx.stroke(Figure.armEdge, with: .color(Palette.coatHighlight.opacity(rimMix)), style: lineStyle(1.6))
        ctx.fill(Figure.fist, with: .color(Palette.skinShadow))
        ctx.stroke(Figure.fistLines, with: .color(Palette.ink), style: lineStyle(2))
        ctx.stroke(Figure.fist, with: .color(Palette.ink), style: lineStyle(3))

        // shirt front, black studs, low waistcoat, lapels: the chest plane turned toward the viewer's left
        var f = ctx
        f.translateBy(x: Figure.turnShift, y: 0)
        f.fill(Figure.shirt, with: .color(Palette.shirtLit))
        var sh = f
        sh.clip(to: Figure.shirt)
        sh.fill(Figure.shirtShade, with: .color(Palette.shirtShadow))
        f.stroke(Figure.shirt, with: .color(Palette.ink), style: lineStyle(2.6))
        for c in Figure.studs {
            f.fill(Path(ellipseIn: Figure.circle(c, 3.8)), with: .color(Palette.ink))
            f.fill(Path(ellipseIn: Figure.circle(CGPoint(x: c.x - 1, y: c.y - 1), 1.1)), with: .color(Palette.studGlint))
        }
        f.fill(Figure.waistcoat, with: .color(Palette.waistcoat))
        var wc = f
        wc.clip(to: Figure.waistcoat)
        wc.fill(Figure.waistcoatShade, with: .color(Palette.waistcoatShadow))
        f.stroke(Figure.waistcoatPlacket, with: .color(Palette.ink.opacity(0.8)), style: lineStyle(1.6))
        f.stroke(Figure.waistcoat, with: .color(Palette.ink), style: lineStyle(3))
        let button = CGPoint(x: 213, y: 306)
        f.fill(Path(ellipseIn: Figure.circle(button, 4.2)), with: .color(Palette.button))
        f.fill(Path(ellipseIn: Figure.circle(CGPoint(x: button.x - 1.2, y: button.y - 1.2), 1.3)), with: .color(Palette.studGlint))
        f.stroke(Path(ellipseIn: Figure.circle(button, 4.2)), with: .color(Palette.ink), style: lineStyle(1.4))
        f.fill(Figure.lapelLeft, with: .color(Palette.coat))
        f.fill(Figure.lapelRight, with: .color(Palette.clothShadow))
        f.stroke(Figure.lapelLeft, with: .color(Palette.ink), style: lineStyle(2.8))
        f.stroke(Figure.lapelRight, with: .color(Palette.ink), style: lineStyle(2.8))
        f.stroke(Figure.lapelLeftEdge, with: .color(Palette.coatHighlight), style: lineStyle(1.5))
        f.stroke(Figure.lapelRightEdge, with: .color(Palette.coatHighlight.opacity(0.7)), style: lineStyle(1.3))
    }

    /// Wing collar and black bow tie, over the bottom of the neck.
    private func drawTie(_ ctx: GraphicsContext) {
        var ctx = ctx
        ctx.translateBy(x: Figure.turnShift, y: 0)
        for (i, wing) in Figure.collarWings.enumerated() {
            ctx.fill(wing, with: .color(i == 0 ? Palette.shirtLit : Palette.shirtShadow))
            ctx.stroke(wing, with: .color(Palette.ink), style: lineStyle(2.4))
        }
        ctx.fill(Figure.bowTie, with: .color(Palette.bowTie))
        ctx.stroke(Figure.bowTieHighlight, with: .color(Palette.bowTieHighlight), style: lineStyle(1.8))
        ctx.stroke(Figure.bowTie, with: .color(Palette.ink), style: lineStyle(2.8))
        ctx.fill(Figure.bowTieKnot, with: .color(Palette.bowTieKnot))
        ctx.stroke(Figure.bowTieKnot, with: .color(Palette.ink), style: lineStyle(2.2))
    }

    /// His right arm (the viewer's left): upper arm, sleeve, cuff and hand, from the chest to the chin.
    private func drawRaisedArm(_ ctx: GraphicsContext) {
        let u = CGFloat(pose.handUp)
        let g = CGFloat(pose.gesture)
        let ear = CGFloat(pose.earCup)
        let shoulder = CGPoint(x: 174, y: 188)
        let elbow = CGPoint(x: 166 - 4 * u - 10 * ear, y: 296 - 26 * u - 30 * ear)
        let wrist = CGPoint(x: 172 + 20 * u - 3 * g - 46 * ear, y: 276 - 78 * u - 52 * ear)
        let a = (-35 - 37 * Double(u) - 8 * Double(g) + 18 * Double(ear)) * .pi / 180

        var c = ctx
        c.translateBy(x: wrist.x, y: wrist.y)
        c.rotate(by: .radians(a))
        c.scaleBy(x: 0.92, y: 0.92)
        c.fill(Figure.cuffLocal, with: .color(Palette.cuff))
        c.stroke(Figure.cuffLocal, with: .color(Palette.ink), style: lineStyle(2.4))

        let upperArm = Figure.limb(shoulder, elbow, 11, 9)
        let forearm = Figure.limb(elbow, wrist, 9, 7.5)
        for p in [upperArm, forearm] {
            ctx.fill(p, with: .color(Palette.coat))
            ctx.stroke(p, with: .color(Palette.ink), style: lineStyle(3.6))
        }
        ctx.fill(upperArm, with: .color(Palette.coat))
        ctx.stroke(Figure.limb(CGPoint(x: shoulder.x - 8, y: shoulder.y + 12), CGPoint(x: elbow.x - 7, y: elbow.y - 10), 0.5, 0.5),
                   with: .color(Palette.coatHighlight.opacity(0.75 + 0.25 * pose.rim)), style: lineStyle(2))

        var h = ctx
        h.translateBy(x: wrist.x, y: wrist.y)
        h.rotate(by: .radians(a))
        h.scaleBy(x: 0.92, y: 0.92)
        h.translateBy(x: 9, y: 0)
        h.rotate(by: .degrees(-22 * Double(g)))
        h.fill(Figure.hand, with: .color(Palette.skinLit))
        var hs = h
        hs.clip(to: Figure.hand)
        hs.fill(Figure.handShade, with: .color(Palette.skinShadow))
        h.stroke(Figure.handFingers, with: .color(Palette.ink), style: lineStyle(2.2))
        h.stroke(Figure.hand, with: .color(Palette.ink), style: lineStyle(3))
        if g > 0.02 {
            var thumb = h
            thumb.translateBy(x: 12, y: -10)
            thumb.rotate(by: .degrees(-30 * Double(g)))
            thumb.fill(Figure.thumb, with: .color(Palette.skinLit))
            thumb.stroke(Figure.thumb, with: .color(Palette.ink), style: lineStyle(3))
        }
    }

    // MARK: - Head & Facial Features (the old head drawing, in head space)

    private func drawNeck(_ ctx: GraphicsContext) {
        ctx.fill(Figure.neck, with: .color(Palette.skinLit))
        var shade = ctx
        shade.clip(to: Figure.neck)
        shade.fill(Figure.neckShadow, with: .color(Palette.skinShadow))
        shade.fill(Figure.neckCoreShadow, with: .color(Palette.skinCore))
        ctx.stroke(Figure.neck, with: .color(Palette.ink), style: lineStyle(4.5))
    }

    private func drawHead(_ ctx: GraphicsContext) {
        // Back hair silhouette
        ctx.fill(Figure.hairBack, with: .color(Palette.hairShadow))
        ctx.stroke(Figure.hairRim, with: .color(Palette.coldRim), style: lineStyle(1.8))
        ctx.stroke(Figure.hairBack, with: .color(Palette.ink), style: lineStyle(4.5))

        // Ears
        ctx.fill(Figure.ears[0], with: .color(Palette.skinLit))
        ctx.stroke(Figure.ears[0], with: .color(Palette.ink), style: lineStyle(3.2))
        ctx.stroke(Figure.earInnerLeft, with: .color(Palette.skinShadow), style: lineStyle(1.8))

        ctx.fill(Figure.ears[1], with: .color(Palette.skinShadow))
        ctx.stroke(Figure.earRimRight, with: .color(Palette.coldRim), style: lineStyle(1.5))
        ctx.stroke(Figure.ears[1], with: .color(Palette.ink), style: lineStyle(3.2))

        // Angular Head Shape
        ctx.fill(Figure.face, with: .color(Palette.skinLit))

        var face = ctx
        face.clip(to: Figure.face)

        // Spot black hard-edged shadow across viewer's right third
        face.fill(Figure.faceShadow, with: .color(Palette.skinShadow))
        face.fill(Figure.faceCoreShadow, with: .color(Palette.skinCore))


        // Angular noir cheekbone & brow character lines
        let browEnergy = min(4, pose.browLift + pose.browRaise * 0.5)
        face.stroke(Figure.foreheadLines, with: .color(Palette.ink.opacity(0.45 + browEnergy * 0.12)), style: lineStyle(1.8))
        face.stroke(Figure.cheekLines, with: .color(Palette.ink.opacity(0.65)), style: lineStyle(2.0))

        // Cold rim light on shadow-side jaw/cheek contour
        ctx.stroke(Figure.faceRim, with: .color(Palette.coldRim), style: lineStyle(1.6))
        // Heavy angular outer contour ink
        ctx.stroke(Figure.face, with: .color(Palette.ink), style: lineStyle(4.5))
    }

    private func drawHairFront(_ ctx: GraphicsContext) {
        ctx.fill(Figure.hairFront, with: .color(Palette.hairLit))

        var hair = ctx
        hair.clip(to: Figure.hairFront)

        // Hard spot black hair shadow on right
        hair.fill(Figure.hairShadow, with: .color(Palette.hairShadow))
        hair.fill(Figure.hairCoreShadow, with: .color(Palette.ink))

        // Crisp graphic comb lines & specular chisel sheen
        hair.stroke(Figure.combLines, with: .color(Palette.ink.opacity(0.6)), style: lineStyle(1.8))
        hair.stroke(Figure.parting, with: .color(Palette.ink), style: lineStyle(2.6))
        hair.stroke(Figure.hairSheen, with: .color(Palette.hairHighlight), style: lineStyle(3.2))

        // Cold rim light on right contour
        ctx.stroke(Figure.hairFrontRim, with: .color(Palette.coldRim), style: lineStyle(1.6))
        ctx.stroke(Figure.hairFront, with: .color(Palette.ink), style: lineStyle(4.5))
    }

    private var blink: Double {
        guard !still else { return 1 }
        let p = time.truncatingRemainder(dividingBy: 4.3)
        let length = 0.18
        guard p < length else { return 1 }
        return abs(p / (length / 2) - 1)
    }

    private func drawEye(_ ctx: GraphicsContext, at c: CGPoint, isLitSide: Bool) {
        let open = CGFloat(min(1, pose.eyeOpen) * blink)
        let w: CGFloat = 9.8

        // Deep-set angular socket shadow under the brow
        let socketPath = isLitSide ? Figure.socketLeft : Figure.socketRight
        ctx.fill(socketPath, with: .color(isLitSide ? Palette.skinShadow.opacity(0.5) : Palette.skinShadow))

        // Lid crease line
        var crease = Path()
        crease.move(to: CGPoint(x: c.x - 9, y: c.y - 5))
        crease.addLine(to: CGPoint(x: c.x, y: c.y - 7 - open * 1.5))
        crease.addLine(to: CGPoint(x: c.x + 9, y: c.y - 4))
        ctx.stroke(crease, with: .color(Palette.ink.opacity(0.65)), style: lineStyle(1.8))

        guard open > 0.22 else {
            // Closed eye: grim, dignified angular downward slit
            var closedLine = Path()
            closedLine.move(to: CGPoint(x: c.x - w, y: c.y + 0.5))
            closedLine.addLine(to: CGPoint(x: c.x, y: c.y + 3.0))
            closedLine.addLine(to: CGPoint(x: c.x + w, y: c.y + 0.5))
            ctx.stroke(closedLine, with: .color(Palette.ink), style: lineStyle(3.4))
            return
        }

        // Heavy, stern, angular graphic novel lids
        let up = CGFloat(max(0, -pose.lookY)) * 1.5
        let top = (5.5 + up) * open
        let bottom = 5.0 * open

        var upper = Path()
        upper.move(to: CGPoint(x: c.x - w, y: c.y + 1))
        upper.addLine(to: CGPoint(x: c.x, y: c.y - top))
        upper.addLine(to: CGPoint(x: c.x + w, y: c.y))

        var eye = upper
        eye.addLine(to: CGPoint(x: c.x + 1, y: c.y + bottom))
        eye.closeSubpath()

        let eyeWhite = isLitSide ? Palette.shirtLit : Palette.shirtShadow
        ctx.fill(eye, with: .color(eyeWhite))

        var inside = ctx
        inside.clip(to: eye)

        // Piercing iris with hard catchlight
        let iris = CGPoint(x: c.x + CGFloat(pose.lookX) * 3.4, y: c.y + CGFloat(pose.lookY) * 2.2)
        inside.fill(Path(ellipseIn: Figure.circle(iris, 4.2)), with: .color(Theme.iris))
        inside.fill(Path(ellipseIn: Figure.circle(iris, 2.0)), with: .color(Palette.ink))
        inside.fill(Path(ellipseIn: Figure.circle(CGPoint(x: iris.x - 1.2, y: iris.y - 1.2), 1.0)), with: .color(Palette.shine))

        ctx.stroke(eye, with: .color(Palette.ink), style: lineStyle(1.8))
        ctx.stroke(upper, with: .color(Palette.ink), style: lineStyle(3.8))

        // Lower eye bag shadow line
        var bag = Path()
        bag.move(to: CGPoint(x: c.x - 7, y: c.y + 6))
        bag.addLine(to: CGPoint(x: c.x + 1, y: c.y + 8.5))
        bag.addLine(to: CGPoint(x: c.x + 7, y: c.y + 6))
        ctx.stroke(bag, with: .color(Palette.ink.opacity(0.4)), style: lineStyle(1.4))
    }

    private func drawBrows(_ ctx: GraphicsContext) {
        let emphasis = Double(level) * pose.talk * 2.4
        for side: CGFloat in [-1, 1] {
            let isLeft = side < 0
            let one = !isLeft ? CGFloat(pose.browRaise) : 0
            let raise = CGFloat(pose.browLift + emphasis) + one

            let inner = CGPoint(x: 140 + side * 8, y: 101 - raise * 0.75)
            let peak = CGPoint(x: 140 + side * 22, y: 94 - raise - one * 0.4)
            let outer = CGPoint(x: 140 + side * 36, y: 102 - raise * 0.5)

            // Heavy, angular, blocky graphic novel eyebrows
            var brow = Path()
            brow.move(to: inner)
            brow.addLine(to: peak)
            brow.addLine(to: outer)
            brow.addLine(to: CGPoint(x: peak.x, y: peak.y + 5.5))
            brow.addLine(to: CGPoint(x: inner.x, y: inner.y + 4.5))
            brow.closeSubpath()

            ctx.fill(brow, with: .color(Palette.brow))
            ctx.stroke(brow, with: .color(Palette.ink), style: lineStyle(2.4))
        }
    }

    private func drawNose(_ ctx: GraphicsContext) {
        // Straight, strong, angular nose bridge
        ctx.stroke(Figure.noseBridge, with: .color(Palette.ink), style: lineStyle(2.4))
        // Solid black cast shadow under nose base
        ctx.fill(Figure.noseShadow, with: .color(Palette.skinShadow))
        ctx.fill(Figure.noseCoreShadow, with: .color(Palette.ink))
        ctx.stroke(Figure.noseBase, with: .color(Palette.ink), style: lineStyle(2.2))
    }

    private func drawMouth(_ ctx: GraphicsContext) {
        let open = mouthOpen

        // Under-lip spot black shadow & chin crease
        ctx.fill(Figure.underLipShadow, with: .color(Palette.skinShadow))

        if open > 0.03 {
            let h = 4 + open * 22
            var mouth = Path()
            mouth.move(to: CGPoint(x: 124, y: 168))
            mouth.addQuadCurve(to: CGPoint(x: 156, y: 168), control: CGPoint(x: 140, y: 164))
            mouth.addQuadCurve(to: CGPoint(x: 140, y: 168 + h), control: CGPoint(x: 160, y: 168 + h * 0.9))
            mouth.addQuadCurve(to: CGPoint(x: 124, y: 168), control: CGPoint(x: 120, y: 168 + h * 0.9))
            mouth.closeSubpath()

            ctx.fill(mouth, with: .color(Palette.mouthInside))

            var teeth = ctx
            teeth.clip(to: mouth)
            teeth.fill(Path(CGRect(x: 124, y: 166, width: 32, height: 4 + open * 3)), with: .color(Palette.shirtLit))
            teeth.fill(Path(ellipseIn: CGRect(x: 126, y: 168 + h * 0.6, width: 28, height: h * 0.4)), with: .color(Palette.lipWarm.opacity(0.4)))

            ctx.stroke(mouth, with: .color(Palette.ink), style: lineStyle(2.8))
        } else {
            // Firm, stern mouth line
            ctx.stroke(Figure.mouthClosed, with: .color(Palette.ink), style: lineStyle(3.0))
            ctx.stroke(Figure.lowerLip, with: .color(Palette.ink.opacity(0.7)), style: lineStyle(1.8))
        }

        ctx.stroke(Figure.chin, with: .color(Palette.ink.opacity(0.65)), style: lineStyle(2.0))

        // Moustache lifts clearly with speech level
        var stache = ctx
        stache.translateBy(x: 140, y: 160 - open * 6.0)
        stache.scaleBy(x: 1 + open * 0.08, y: 1)
        stache.translateBy(x: -140, y: -160)

        // Base lit & shadow wings
        stache.fill(Figure.moustacheLeft, with: .color(Palette.moustache))
        stache.fill(Figure.moustacheRight, with: .color(Palette.moustacheShadow))

        // Spot black cast shadow directly under moustache
        stache.stroke(Figure.moustache, with: .color(Palette.ink), style: lineStyle(3.0))
        stache.stroke(Figure.moustacheStrands, with: .color(Palette.ink.opacity(0.55)), style: lineStyle(1.6))
    }

    private func drawSpectacles(_ ctx: GraphicsContext) {
        var g = ctx
        g.opacity = pose.spectacles
        g.fill(Figure.lenses, with: .color(Palette.coldRim.opacity(0.25)))
        g.stroke(Figure.lenses, with: .color(Palette.ink), style: lineStyle(5.4))
        g.stroke(Figure.lenses, with: .color(Theme.accent), style: lineStyle(2.4))
        g.stroke(Figure.spectacleWire, with: .color(Palette.ink), style: lineStyle(4))
        g.stroke(Figure.spectacleWire, with: .color(Theme.accent), style: lineStyle(1.8))
        g.stroke(Figure.lensGleam, with: .color(Palette.shine), style: lineStyle(1.8))
    }
}

// MARK: - Palette Constants

private enum Palette {
    static let ground = Color(rgb: 0x03050A)
    static let grain = Color(rgb: 0xC6D3F2).opacity(0.07)
    static let trouser = Color(rgb: 0x0D1118)
    static let trouserShadow = Color(rgb: 0x060910)
    static let shoe = Color(rgb: 0x0A0D14)
    static let plinthTop = Color(rgb: 0x7C828E)
    static let plinthLit = Color(rgb: 0xA7ADB8)
    static let plinthRing = Color(rgb: 0x6E747C)
    static let plinthGrain = Color(rgb: 0xD2D6DA).opacity(0.22)
    static let plinthSide = Color(rgb: 0x4A5060)
    static let plinthSideShade = Color(rgb: 0x20242E)
    static let ink = Color(rgb: 0x07090F)
    static let panelEdge = Color(rgb: 0x05070D)
    static let panelLight = Color(rgb: 0x1C2A44)
    static let coldRim = Color(rgb: 0x8FB3D9)

    // Night city behind him: deep blue sky, a pale moon, art-deco towers with lit windows
    static let skyTop = Color(rgb: 0x060D26)
    static let skyMid = Color(rgb: 0x1E44A0)
    static let skyLow = Color(rgb: 0x3A62C0)
    static let moon = Color(rgb: 0xEAF0FA)
    static let moonGlow = Color(rgb: 0xB7CAF0)
    static let towerFar = Color(rgb: 0x4668BA)
    static let towerNear = Color(rgb: 0x06080E)
    static let towerDeep = Color(rgb: 0x2C4580)
    static let windowFar = Color(rgb: 0x9AB8F0).opacity(0.7)
    static let windowNear = Color(rgb: 0x9AB8F0).opacity(0.75)

    // Skin tones: lit, mid, shadow, darkest core
    static let skinLit = Color(rgb: 0xDDAA86)
    static let skinMid = Color(rgb: 0xB98868)
    static let skinShadow = Color(rgb: 0x9A6A52)
    static let skinCore = Color(rgb: 0x5E3D31)

    // Receding swept-back grey hair
    static let hairLit = Color(rgb: 0xC3C8CF)
    static let hairShadow = Color(rgb: 0x5E6670)
    static let hairHighlight = Color(rgb: 0xE6E9ED)
    static let brow = Color(rgb: 0x484E57)
    static let moustache = Color(rgb: 0xB4B9C0)
    static let moustacheShadow = Color(rgb: 0x5E6670)

    // Tailcoat & Suit
    static let coat = Color(rgb: 0x0B0E16)
    static let cuff = Color(rgb: 0xF4F6FA)
    static let creaseLine = Color(rgb: 0x1D2433)
    static let shoeShine = Color(rgb: 0x5A6478)
    static let studGlint = Color(rgb: 0x9AA3B8)
    static let contactShadow = Color(rgb: 0x0A0F1E)
    static let lipWarm = Color(rgb: 0xB8704A)
    static let button = Color(rgb: 0x2A2F3C)
    static let bowTieKnot = Color(rgb: 0x1A1D26)
    static let coatHighlight = Color(rgb: 0x2F4270)
    static let clothShadow = Color(rgb: 0x05070D)
    static let waistcoat = Color(rgb: 0x12151D)
    static let waistcoatShadow = Color(rgb: 0x0D121B)

    // White wing collar, shirt front & pocket square
    static let shirtLit = Color(rgb: 0xE8ECF2)
    static let shirtShadow = Color(rgb: 0x8C9AB0)
    static let bowTie = Color(rgb: 0x07090F)
    static let bowTieHighlight = Color(rgb: 0x1D2636)

    // Mouth interior
    static let mouthInside = Color(rgb: 0x2A0F0F)
    static let shine = Color(rgb: 0xFFFFFF)
}

private extension Color {
    init(rgb: UInt32) {
        self.init(
            .sRGB,
            red: Double((rgb >> 16) & 0xFF) / 255.0,
            green: Double((rgb >> 8) & 0xFF) / 255.0,
            blue: Double(rgb & 0xFF) / 255.0,
            opacity: 1.0
        )
    }
}

// MARK: - Geometry & Inking Shapes

private enum Figure {
    static let eyes = [CGPoint(x: 118, y: 114), CGPoint(x: 162, y: 114)]

    private static let auras: [Gradient] = [Palette.coldRim, Palette.coldRim, Theme.thinking, Palette.coldRim]
        .map { Gradient(colors: [$0, $0.opacity(0)]) }

    static func aura(_ phase: Assistant.Phase) -> Gradient {
        switch phase {
        case .sleeping, .listening: return auras[0]
        case .heard, .reading, .approving: return auras[1]
        case .thinking, .preparing, .executing: return auras[2]
        case .speaking: return auras[3]
        }
    }

    static func circle(_ c: CGPoint, _ r: CGFloat) -> CGRect {
        CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
    }

    static func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x, y: y)
    }

    static func both(_ path: Path) -> [Path] {
        [path, path.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 280, ty: 0))]
    }

    static func symmetric(_ path: Path) -> Path {
        var p = path
        p.addPath(path.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 280, ty: 0)))
        return p
    }

    /// Rounded outline through the given points (x, y pairs): each point is a soft corner.
    static func smooth(_ v: [CGFloat]) -> Path {
        var p = Path()
        let n = v.count / 2
        guard n > 2 else { return p }
        func at(_ i: Int) -> CGPoint { CGPoint(x: v[(i % n) * 2], y: v[(i % n) * 2 + 1]) }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        p.move(to: mid(at(n - 1), at(0)))
        for i in 0..<n { p.addQuadCurve(to: mid(at(i), at(i + 1)), control: at(i)) }
        p.closeSubpath()
        return p
    }

    /// Straight-edged outline through the given points (x, y pairs).
    static func poly(_ v: [CGFloat]) -> Path {
        var p = Path()
        for i in 0..<(v.count / 2) {
            let q = CGPoint(x: v[i * 2], y: v[i * 2 + 1])
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        p.closeSubpath()
        return p
    }

    /// A tube from `a` to `b`, `w0` and `w1` the half-widths at each end.
    static func limb(_ a: CGPoint, _ b: CGPoint, _ w0: CGFloat, _ w1: CGFloat) -> Path {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = max(1, (dx * dx + dy * dy).squareRoot())
        let nx = -dy / len, ny = dx / len
        return smooth([a.x + nx * w0, a.y + ny * w0, b.x + nx * w1, b.y + ny * w1,
                       b.x - nx * w1, b.y - ny * w1, a.x - nx * w0, a.y - ny * w0])
    }

    // MARK: - Night city

    static let panelBottom: CGFloat = 704
    static let figureTop: CGFloat = 69
    static let figureScale: CGFloat = 0.95
    static let legStretch: CGFloat = 1.12
    static let turnShift: CGFloat = -8
    static let panel = Path(roundedRect: CGRect(x: 8, y: 8, width: 402, height: panelBottom - 8), cornerRadius: 30)

    /// Near-black at the top, deep royal blue through the middle.
    static let sky = Gradient(stops: [
        .init(color: Palette.skyTop, location: 0),
        .init(color: Palette.skyMid, location: 0.5),
        .init(color: Palette.skyLow, location: 0.82),
    ])

    /// A pale moon in the upper left, where the signal was.
    static let moon = pt(100, 124)

    private static let baseline: CGFloat = 560
    private typealias Tower = (x: CGFloat, w: CGFloat, top: CGFloat, spire: Bool)

    /// Far towers: lighter steel-blue, taller. The figure hides the middle.
    private static let farSpecs: [Tower] = [
        (22, 38, 300, false), (62, 30, 262, true), (98, 36, 318, false), (126, 26, 280, false),
        (296, 30, 252, false), (322, 44, 188, true), (368, 34, 292, false), (394, 28, 322, false),
    ]
    /// Near towers: dark navy, shorter, stepped tops and a few spires.
    private static let nearSpecs: [Tower] = [
        (-4, 44, 292, false), (40, 34, 348, true), (78, 42, 318, false), (118, 30, 392, false),
        (304, 38, 346, true), (326, 46, 312, false), (370, 54, 378, false),
    ]

    /// Stepped deco silhouettes: a body, a set-back crown, a top step and, on some, a spire.
    private static func towers(_ specs: [Tower]) -> Path {
        var p = Path()
        for t in specs {
            p.addRect(CGRect(x: t.x, y: t.top + 26, width: t.w, height: baseline - t.top - 26))
            p.addRect(CGRect(x: t.x + t.w * 0.14, y: t.top + 10, width: t.w * 0.72, height: 18))
            p.addRect(CGRect(x: t.x + t.w * 0.3, y: t.top, width: t.w * 0.4, height: 12))
            if t.spire { p.addRect(CGRect(x: t.x + t.w / 2 - 2, y: t.top - 36, width: 4, height: 38)) }
        }
        return p
    }

    /// Each tower's window grid: a fixed, scattered few lit (one in `lit`). The second path holds the
    /// ones that go dark while he stands by.
    private static func windows(_ specs: [Tower], size: CGSize, lit: Int) -> (steady: Path, dim: Path) {
        var steady = Path(), dim = Path()
        for (i, t) in specs.enumerated() {
            var row = 0
            var y = t.top + 36
            while y < baseline - 40 {
                var col = 0
                var wx = t.x + 6
                while wx + size.width < t.x + t.w - 5 {
                    if (i &* 7 &+ row &* 13 &+ col &* 5 &+ row &* col) % lit == 0 {
                        let r = CGRect(x: wx, y: y, width: size.width, height: size.height)
                        if (row + col + i) % 3 == 0 { dim.addRect(r) } else { steady.addRect(r) }
                    }
                    wx += size.width + 5
                    col += 1
                }
                y += size.height + 8
                row += 1
            }
        }
        return (steady, dim)
    }

    private static let deepSpecs: [Tower] = [
        (0, 30, 340, false), (84, 28, 286, true), (112, 30, 332, false),
        (272, 28, 296, true), (300, 26, 270, false), (352, 30, 310, false), (384, 34, 350, false),
    ]
    static let deepTowers = towers(deepSpecs)
    static let farTowers = towers(farSpecs)
    static let nearTowers = towers(nearSpecs)
    private static let farWin = windows(farSpecs, size: CGSize(width: 3, height: 4.5), lit: 14)
    private static let nearWin = windows(nearSpecs, size: CGSize(width: 4, height: 6), lit: 9)
    static let farWindows = farWin.steady
    static let farWindowsDim = farWin.dim
    static let nearWindows = nearWin.steady
    static let nearWindowsDim = nearWin.dim

    /// Near-black ground and low rooftops behind the plinth.
    static let ground: Path = {
        var p = Path()
        p.addRect(CGRect(x: 0, y: 462, width: 118, height: 300))
        p.addRect(CGRect(x: 0, y: 436, width: 52, height: 40))
        p.addRect(CGRect(x: 0, y: 520, width: 418, height: 220))
        p.addRect(CGRect(x: 118, y: 470, width: 40, height: 60))
        p.addRect(CGRect(x: 290, y: 486, width: 128, height: 40))
        p.addRect(CGRect(x: 350, y: 452, width: 68, height: 40))
        p.addRect(CGRect(x: 150, y: 494, width: 150, height: 40))
        return p
    }()

    /// Fine film grain over the night scene, fixed so frames don't flicker.
    private static func grainPath(count: Int, in rect: CGRect, seed s0: UInt32, size: CGFloat) -> Path {
        var p = Path()
        var seed = s0
        for _ in 0..<count {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let x = rect.minX + CGFloat(seed >> 8 & 0xFFF) / 4096 * rect.width
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let y = rect.minY + CGFloat(seed >> 8 & 0xFFF) / 4096 * rect.height
            p.addRect(CGRect(x: x, y: y, width: size, height: size))
        }
        return p
    }

    static let grain = grainPath(count: 8000, in: CGRect(x: 8, y: 8, width: 402, height: 696), seed: 0x2F6B_1D35, size: 1.1)

    // MARK: - Plinth

    private static let plinthRx: CGFloat = 146
    private static let plinthRy: CGFloat = 34
    private static let plinthDepth: CGFloat = 28
    private static let plinthY: CGFloat = 662
    static let plinthCentre = pt(208, 662)
    static let plinthTop = Path(ellipseIn: CGRect(x: 208 - plinthRx, y: plinthY - plinthRy, width: plinthRx * 2, height: plinthRy * 2))
    static let plinthSide: Path = {
        // the side band: two straight sides and the lower half of the foot ellipse, one outline
        var p = Path()
        let l = 208 - plinthRx, r = 208 + plinthRx, b = plinthY + plinthDepth, k: CGFloat = 0.5523
        p.move(to: pt(l, plinthY))
        p.addLine(to: pt(l, b))
        p.addCurve(to: pt(208, b + plinthRy), control1: pt(l, b + plinthRy * k), control2: pt(208 - plinthRx * k, b + plinthRy))
        p.addCurve(to: pt(r, b), control1: pt(208 + plinthRx * k, b + plinthRy), control2: pt(r, b + plinthRy * k))
        p.addLine(to: pt(r, plinthY))
        p.closeSubpath()
        return p
    }()
    static let plinthGrain = grainPath(count: 1100, in: CGRect(x: 62, y: 630, width: 292, height: 68), seed: 0x51F1_7A0B, size: 1.5)
    static let shoeShadows = [CGRect(x: 152, y: 636, width: 92, height: 15), CGRect(x: 180, y: 660, width: 92, height: 15)]

    // MARK: - Lower body (a tall, slim figure: crotch at about 57% of his height)

    /// The split coat tails, behind the legs, down to mid-thigh.
    static let tails = poly([236, 326, 272, 322, 292, 366, 306, 440, 302, 466, 288, 460, 278, 476, 262, 464, 250, 446, 240, 384])
    static let tailEdge: Path = {
        var p = Path()
        p.move(to: pt(278, 328)); p.addLine(to: pt(294, 368)); p.addLine(to: pt(304, 440)); p.addLine(to: pt(301, 464))
        p.move(to: pt(268, 440)); p.addLine(to: pt(278, 474))
        return p
    }()
    static let legLeft = smooth([176, 300, 216, 300, 226, 360, 224, 440, 222, 520, 223, 598, 190, 598, 189, 520, 186, 440, 172, 366])
    static let legRight = smooth([206, 300, 258, 300, 268, 364, 262, 440, 252, 520, 250, 620, 216, 620, 216, 520, 219, 440, 204, 380])
    static let legCrease: Path = {
        var p = Path()
        p.move(to: pt(240, 392)); p.addLine(to: pt(236, 500)); p.addLine(to: pt(234, 608))
        return p
    }()
    /// Narrow, long black oxfords, the toes angled out to the viewer's left.
    static let shoes = [oxford(heelX: 224, soleY: 643, length: 62), oxford(heelX: 252, soleY: 667, length: 62)]
    static let shoeShines: [Path] = {
        var a = Path(); a.move(to: pt(224 - 40, 643 - 9)); a.addQuadCurve(to: pt(224 - 20, 643 - 14), control: pt(224 - 30, 643 - 14))
        var b = Path(); b.move(to: pt(252 - 40, 667 - 9)); b.addQuadCurve(to: pt(252 - 20, 667 - 14), control: pt(252 - 30, 667 - 14))
        return [a, b]
    }()

    /// A slim dress shoe in profile: a pointed toe to the left, a low heel, the top tucked under the trouser hem.
    static func oxford(heelX x: CGFloat, soleY y: CGFloat, length L: CGFloat) -> Path {
        var p = Path()
        p.move(to: pt(x + 3, y - 22))
        p.addLine(to: pt(x + 4, y - 6))
        p.addQuadCurve(to: pt(x - 4, y), control: pt(x + 4, y))
        p.addLine(to: pt(x - L * 0.72, y))
        p.addQuadCurve(to: pt(x - L, y - 4), control: pt(x - L * 0.94, y))
        p.addQuadCurve(to: pt(x - L * 0.62, y - 12), control: pt(x - L * 0.92, y - 9))
        p.addQuadCurve(to: pt(x - L * 0.36, y - 22), control: pt(x - L * 0.5, y - 14))
        p.closeSubpath()
        return p
    }

    // MARK: - Torso

    /// The coat body, shoulders to the hem, cut away in front over the waistcoat.
    static let coat = smooth([194, 160, 174, 170, 163, 192, 160, 232, 160, 284, 162, 332, 165, 372, 174, 380, 186, 380,
                              192, 352, 200, 326, 214, 314, 228, 326, 238, 352, 244, 380, 256, 380, 262, 340,
                              264, 290, 264, 232, 260, 196, 246, 170, 232, 160])
    static let coatShade = poly([246, 160, 310, 160, 310, 400, 238, 400, 240, 346, 232, 326, 252, 290, 252, 230])
    static let coatLitEdge: Path = {
        var p = Path()
        p.move(to: pt(190, 164)); p.addQuadCurve(to: pt(166, 190), control: pt(174, 170))
        p.move(to: pt(172, 376)); p.addLine(to: pt(188, 376)); p.addLine(to: pt(194, 352)); p.addLine(to: pt(201, 328)); p.addLine(to: pt(213, 316))
        return p
    }()
    /// His left arm (the viewer's right), hanging straight, white cuff, loosely closed hand.
    static let armHang = smooth([246, 176, 264, 180, 278, 200, 285, 250, 284, 300, 280, 366, 259, 366, 258, 300, 255, 250, 248, 212])
    static let armEdge: Path = {
        var p = Path()
        p.move(to: pt(272, 190)); p.addQuadCurve(to: pt(283, 250), control: pt(282, 212)); p.addLine(to: pt(278, 360))
        return p
    }()
    static let cuffRight = poly([257, 358, 285, 358, 286, 379, 258, 379])
    static let fist = smooth([261, 381, 282, 381, 286, 401, 279, 419, 265, 419, 258, 401])
    static let fistLines: Path = {
        var p = Path()
        for y: CGFloat in [393, 402, 411] { p.move(to: pt(265, y)); p.addLine(to: pt(280, y + 1)) }
        return p
    }()

    static let shirt = poly([196, 164, 232, 162, 240, 236, 234, 262, 213, 286, 192, 262, 194, 232])
    static let shirtShade = poly([222, 160, 240, 160, 240, 264, 213, 286, 226, 240])
    static let studs = [CGPoint(x: 214, y: 198), CGPoint(x: 214, y: 226), CGPoint(x: 214, y: 254)]
    static let waistcoat = smooth([192, 262, 212, 284, 234, 262, 238, 296, 236, 312, 214, 324, 192, 312, 190, 296])
    static let waistcoatShade = poly([214, 270, 244, 270, 244, 330, 214, 330])
    static let waistcoatPlacket: Path = {
        var p = Path()
        p.move(to: pt(212, 286)); p.addLine(to: pt(213, 322))
        return p
    }()
    static let lapelLeft = poly([196, 164, 174, 176, 170, 212, 178, 256, 197, 302, 203, 298, 197, 262, 198, 230, 201, 170])
    static let lapelRight = poly([230, 162, 250, 174, 259, 212, 253, 256, 236, 300, 230, 296, 235, 262, 235, 230, 232, 168])
    static let lapelLeftEdge: Path = {
        var p = Path()
        p.move(to: pt(176, 178)); p.addLine(to: pt(172, 212)); p.addLine(to: pt(180, 254)); p.addLine(to: pt(197, 298))
        return p
    }()
    static let lapelRightEdge: Path = {
        var p = Path()
        p.move(to: pt(249, 176)); p.addLine(to: pt(257, 212)); p.addLine(to: pt(251, 254)); p.addLine(to: pt(236, 296))
        return p
    }()
    static let frontEdgeRight: Path = {
        var p = Path()
        p.move(to: pt(214, 314)); p.addLine(to: pt(228, 326)); p.addLine(to: pt(238, 352)); p.addLine(to: pt(244, 378))
        return p
    }()

    static let collarWings = [
        poly([205, 158, 193, 150, 188, 166, 208, 171]),
        poly([221, 158, 233, 150, 239, 166, 219, 171]),
    ]
    static let bowTie = poly([213, 172, 190, 162, 186, 173, 190, 185, 213, 175, 236, 185, 240, 173, 236, 162])
    static let bowTieHighlight: Path = {
        var p = Path()
        p.move(to: pt(192, 166)); p.addLine(to: pt(207, 171))
        return p
    }()
    static let bowTieKnot = smooth([207, 168, 219, 168, 220, 180, 206, 180])

    // MARK: - Raised arm (drawn in its own rotated frame, x along the hand)

    static let cuffLocal = poly([-7, -10.5, 10, -11.5, 10, 11.5, -7, 10.5])
    /// The hand, local to the wrist: fingers curled to the right.
    static let hand = smooth([0, -11, 18, -14, 38, -8, 44, 4, 34, 13, 14, 14, 0, 10])
    static let handShade = poly([0, 4, 44, 4, 44, 20, 0, 20])
    static let handFingers: Path = {
        var p = Path()
        for (i, y) in [CGFloat(-6), 1, 8].enumerated() {
            let x = CGFloat(24 + i * 2)
            p.move(to: pt(x, y)); p.addQuadCurve(to: pt(x + 14, y + 4), control: pt(x + 12, y - 4))
        }
        return p
    }()
    static let thumb = smooth([0, 0, 14, -4, 24, -2, 24, 4, 12, 8])

    // MARK: - Neck

    static let neck: Path = {
        var p = Path()
        p.move(to: pt(122, 150))
        p.addLine(to: pt(122, 204))
        p.addLine(to: pt(158, 204))
        p.addLine(to: pt(158, 150))
        p.closeSubpath()
        return p
    }()

    static let neckShadow: Path = {
        var p = Path()
        p.move(to: pt(136, 150))
        p.addLine(to: pt(158, 150))
        p.addLine(to: pt(158, 204))
        p.addLine(to: pt(144, 204))
        p.addLine(to: pt(136, 178))
        p.closeSubpath()
        return p
    }()

    static let neckCoreShadow: Path = {
        var p = Path()
        p.move(to: pt(142, 150))
        p.addLine(to: pt(158, 150))
        p.addLine(to: pt(158, 178))
        p.addLine(to: pt(146, 172))
        p.closeSubpath()
        return p
    }()


    // MARK: - Head & Angular Face

    /// Sharper cheekbones, chiseled temples and a firm angular chin
    static let face: Path = {
        var p = Path()
        p.move(to: pt(140, 62))
        p.addLine(to: pt(96, 94))
        p.addLine(to: pt(94, 122))
        p.addLine(to: pt(98, 140))
        p.addLine(to: pt(105, 162))
        p.addLine(to: pt(124, 184))
        p.addLine(to: pt(134, 188))
        p.addLine(to: pt(146, 188))
        p.addLine(to: pt(156, 184))
        p.addLine(to: pt(175, 162))
        p.addLine(to: pt(182, 140))
        p.addLine(to: pt(186, 122))
        p.addLine(to: pt(184, 94))
        p.closeSubpath()
        return p
    }()

    /// Spot black hard shadow over viewer's right third of the face
    static let faceShadow: Path = {
        var p = Path()
        p.move(to: pt(144, 63))
        p.addLine(to: pt(142, 98))
        p.addLine(to: pt(148, 106))
        p.addLine(to: pt(144, 128))
        p.addLine(to: pt(152, 138))
        p.addLine(to: pt(146, 156))
        p.addLine(to: pt(156, 184))
        p.addLine(to: pt(175, 162))
        p.addLine(to: pt(182, 140))
        p.addLine(to: pt(186, 122))
        p.addLine(to: pt(184, 94))
        p.addLine(to: pt(144, 63))
        p.closeSubpath()
        return p
    }()

    static let faceCoreShadow: Path = {
        var p = Path()
        p.move(to: pt(162, 128))
        p.addLine(to: pt(184, 136))
        p.addLine(to: pt(175, 162))
        p.addLine(to: pt(156, 184))
        p.addLine(to: pt(154, 160))
        p.closeSubpath()
        return p
    }()

    static let faceRim: Path = {
        var p = Path()
        p.move(to: pt(184, 96))
        p.addLine(to: pt(186, 122))
        p.addLine(to: pt(182, 140))
        p.addLine(to: pt(175, 162))
        p.addLine(to: pt(156, 184))
        p.addLine(to: pt(146, 188))
        return p
    }()

    static let ears: [Path] = [
        Path(roundedRect: CGRect(x: 86, y: 112, width: 13, height: 29), cornerRadius: 5),
        Path(roundedRect: CGRect(x: 181, y: 112, width: 13, height: 29), cornerRadius: 5)
    ]

    static let earInnerLeft: Path = {
        var p = Path()
        p.move(to: pt(92, 118))
        p.addLine(to: pt(94, 134))
        return p
    }()

    static let earRimRight: Path = {
        var p = Path()
        p.move(to: pt(194, 114))
        p.addLine(to: pt(194, 139))
        return p
    }()

    static let socketLeft: Path = {
        var p = Path()
        p.move(to: pt(107, 105))
        p.addLine(to: pt(129, 105))
        p.addLine(to: pt(124, 114))
        p.addLine(to: pt(110, 114))
        p.closeSubpath()
        return p
    }()

    static let socketRight: Path = {
        var p = Path()
        p.move(to: pt(151, 105))
        p.addLine(to: pt(173, 105))
        p.addLine(to: pt(170, 116))
        p.addLine(to: pt(156, 116))
        p.closeSubpath()
        return p
    }()

    static let foreheadLines: Path = {
        var p = Path()
        p.move(to: pt(124, 82))
        p.addLine(to: pt(156, 82))
        p.move(to: pt(128, 88))
        p.addLine(to: pt(152, 88))
        return p
    }()

    static let cheekLines: Path = {
        var p = Path()
        p.move(to: pt(128, 144))
        p.addLine(to: pt(120, 172))
        return symmetric(p)
    }()

    // MARK: - Nose & Mouth

    static let noseBridge: Path = {
        var p = Path()
        p.move(to: pt(136, 104))
        p.addLine(to: pt(133, 144))
        p.addLine(to: pt(129, 147))
        return p
    }()

    static let noseShadow: Path = {
        var p = Path()
        p.move(to: pt(133, 144))
        p.addLine(to: pt(148, 144))
        p.addLine(to: pt(146, 151))
        p.addLine(to: pt(133, 151))
        p.closeSubpath()
        return p
    }()

    static let noseCoreShadow: Path = {
        var p = Path()
        p.move(to: pt(138, 145))
        p.addLine(to: pt(146, 145))
        p.addLine(to: pt(143, 150))
        p.closeSubpath()
        return p
    }()

    static let noseBase: Path = {
        var p = Path()
        p.move(to: pt(129, 147))
        p.addLine(to: pt(134, 151))
        p.addLine(to: pt(146, 151))
        p.addLine(to: pt(150, 147))
        return p
    }()

    static let mouthClosed: Path = {
        var p = Path()
        p.move(to: pt(129, 170))
        p.addLine(to: pt(140, 171))
        p.addLine(to: pt(151, 169.5))
        return p
    }()

    static let lowerLip: Path = {
        var p = Path()
        p.move(to: pt(134, 175))
        p.addLine(to: pt(146, 175))
        return p
    }()

    static let underLipShadow: Path = {
        var p = Path()
        p.move(to: pt(135, 176))
        p.addLine(to: pt(145, 176))
        p.addLine(to: pt(143, 180))
        p.addLine(to: pt(137, 180))
        p.closeSubpath()
        return p
    }()

    static let chin: Path = {
        var p = Path()
        p.move(to: pt(134, 183))
        p.addLine(to: pt(146, 183))
        return p
    }()

    static let moustacheLeft: Path = {
        var p = Path()
        p.move(to: pt(140, 155))
        p.addLine(to: pt(122, 158))
        p.addLine(to: pt(114, 168))
        p.addLine(to: pt(128, 165))
        p.addLine(to: pt(140, 163))
        p.closeSubpath()
        return p
    }()

    static let moustacheRight: Path = {
        moustacheLeft.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 280, ty: 0))
    }()

    static let moustache: Path = {
        var p = moustacheLeft
        p.addPath(moustacheRight)
        return p
    }()

    static let moustacheStrands: Path = {
        var p = Path()
        p.move(to: pt(134, 157))
        p.addLine(to: pt(124, 163))
        p.move(to: pt(128, 157))
        p.addLine(to: pt(119, 164))
        return symmetric(p)
    }()

    // MARK: - Hair

    static let hairBack: Path = {
        var p = Path()
        p.move(to: pt(94, 126))
        p.addLine(to: pt(84, 82))
        p.addLine(to: pt(140, 36))
        p.addLine(to: pt(196, 82))
        p.addLine(to: pt(186, 126))
        p.closeSubpath()
        return p
    }()

    static let hairRim: Path = {
        var p = Path()
        p.move(to: pt(158, 44))
        p.addLine(to: pt(196, 82))
        p.addLine(to: pt(186, 126))
        return p
    }()

    static let hairFront: Path = {
        var p = Path()
        p.move(to: pt(94, 116))
        p.addLine(to: pt(86, 78))
        p.addLine(to: pt(140, 37))
        p.addLine(to: pt(194, 78))
        p.addLine(to: pt(186, 118))
        p.addLine(to: pt(180, 92))
        p.addLine(to: pt(146, 68))
        p.addLine(to: pt(114, 76))
        p.addLine(to: pt(98, 116))
        p.closeSubpath()
        return p
    }()

    static let hairFrontRim: Path = {
        var p = Path()
        p.move(to: pt(156, 44))
        p.addLine(to: pt(194, 78))
        p.addLine(to: pt(186, 118))
        return p
    }()

    static let hairShadow: Path = {
        var p = Path()
        p.move(to: pt(140, 37))
        p.addLine(to: pt(194, 78))
        p.addLine(to: pt(186, 118))
        p.addLine(to: pt(180, 92))
        p.addLine(to: pt(146, 68))
        p.closeSubpath()
        return p
    }()

    static let hairCoreShadow: Path = {
        var p = Path()
        p.move(to: pt(162, 52))
        p.addLine(to: pt(194, 78))
        p.addLine(to: pt(182, 102))
        p.closeSubpath()
        return p
    }()

    static let parting: Path = {
        var p = Path()
        p.move(to: pt(114, 76))
        p.addLine(to: pt(120, 37))
        return p
    }()

    static let combLines: Path = {
        var p = Path()
        for i in 0..<5 {
            let x = 124 + CGFloat(i) * 12
            p.move(to: pt(x, 70 + CGFloat(i) * 1.5))
            p.addLine(to: pt(x + 10 + CGFloat(i) * 2.5, 40 + CGFloat(i) * 4.5))
        }
        p.move(to: pt(110, 52))
        p.addLine(to: pt(98, 96))
        p.move(to: pt(115, 44))
        p.addLine(to: pt(104, 92))
        return p
    }()

    static let hairSheen: Path = {
        var p = Path()
        p.move(to: pt(130, 48))
        p.addLine(to: pt(168, 62))
        return p
    }()

    // MARK: - Spectacles

    static let lenses: Path = {
        var p = Path()
        p.move(to: pt(106, 116))
        p.addLine(to: pt(130, 116))
        p.addLine(to: pt(124, 128))
        p.addLine(to: pt(112, 128))
        p.closeSubpath()
        return symmetric(p)
    }()

    static let spectacleWire: Path = {
        var p = Path()
        p.move(to: pt(130, 117))
        p.addLine(to: pt(150, 117))
        p.move(to: pt(106, 116))
        p.addLine(to: pt(94, 118))
        p.move(to: pt(174, 116))
        p.addLine(to: pt(186, 118))
        return p
    }()

    static let lensGleam: Path = {
        var p = Path()
        p.move(to: pt(110, 118))
        p.addLine(to: pt(116, 118))
        p.move(to: pt(154, 118))
        p.addLine(to: pt(160, 118))
        return p
    }()


    // MARK: - Comic Furniture & Effects
    static let sparkle: Path = {
        var p = Path()
        p.move(to: pt(0, -1))
        p.addLine(to: pt(0.3, -0.3))
        p.addLine(to: pt(1, 0))
        p.addLine(to: pt(0.3, 0.3))
        p.addLine(to: pt(0, 1))
        p.addLine(to: pt(-0.3, 0.3))
        p.addLine(to: pt(-1, 0))
        p.addLine(to: pt(-0.3, -0.3))
        p.closeSubpath()
        return p
    }()

    static let zGlyph: Path = {
        var p = Path()
        p.move(to: pt(-0.4, -0.5))
        p.addLine(to: pt(0.4, -0.5))
        p.addLine(to: pt(-0.4, 0.5))
        p.addLine(to: pt(0.4, 0.5))
        return p
    }()

}
