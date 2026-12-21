import SwiftUI

/// Alfred's face: an elderly English butler, drawn comic-book style (ink outlines, flat colour, halftone
/// dots) head and shoulders in his black tailcoat, on a cream paper panel. His pose
/// shows the state; his mouth and moustache follow your voice. Poses blend over a moment when the
/// state changes.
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
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: CreaturePainter.side, maxHeight: CreaturePainter.side)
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
            let s = min(size.width, size.height) / CreaturePainter.side
            ctx.translateBy(x: (size.width - CreaturePainter.side * s) / 2, y: (size.height - CreaturePainter.side * s) / 2)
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
    var sleepy: Double = 0      // 1 asleep: dimmer, paler, breathing instead of swaying
    var talk: Double = 0        // how far the mouth may open
    var spectacles: Double = 0  // half-moon spectacles, faded in while thinking
    var glow: Double = 0        // the slow rings of thought behind his head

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
            tilt = -3; lift = -5; bow = 1; eyeOpen = 0; sleepy = 1
        case .listening:
            tilt = 3 + sin(c * 0.7) * 1.2; lift = sin(c * 0.9) * 0.6; browLift = 1.5
        case .heard:
            tilt = 1; lift = 2.5; browLift = 3.5
        case .thinking:
            tilt = -2 + sin(c * 0.8) * 1.5; browLift = 0.5; browRaise = 5; lookX = 0.75; lookY = -0.8
            spectacles = 1; glow = 1
        case .speaking:
            tilt = sin(c * 1.3) * 1.8; talk = 1; browLift = 0.6
        }
    }

    func blended(from a: CreaturePose, by t: Double) -> CreaturePose {
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
        var p = self
        p.tilt = mix(a.tilt, tilt); p.lift = mix(a.lift, lift); p.bow = mix(a.bow, bow)
        p.eyeOpen = mix(a.eyeOpen, eyeOpen); p.browLift = mix(a.browLift, browLift); p.browRaise = mix(a.browRaise, browRaise)
        p.lookX = mix(a.lookX, lookX); p.lookY = mix(a.lookY, lookY); p.sleepy = mix(a.sleepy, sleepy)
        p.talk = mix(a.talk, talk); p.spectacles = mix(a.spectacles, spectacles); p.glow = mix(a.glow, glow)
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

/// Draws the butler in his comic panel on a 280×280 canvas.
private struct CreaturePainter {
    static let side: CGFloat = 280

    let phase: Assistant.Phase
    let level: CGFloat
    /// Wall-clock seconds, for motion that does not depend on the state's speed (blinks, breathing).
    let time: Double
    /// The phase clock: seconds scaled by each state's speed, continuous across state changes.
    let clock: Double
    let pose: CreaturePose
    /// 0 just after a state change, 1 once settled; fades the old aura out and the new extras in.
    let arrival: Double
    let previous: Assistant.Phase
    /// Seconds since the last state change, for one-off gestures such as the nod on "Yes?".
    let since: Double
    let still: Bool

    init(phase: Assistant.Phase, level: CGFloat, time: Double, motion: CreatureMotion, still: Bool) {
        self.phase = phase
        self.level = level
        self.still = still
        if still {
            self.time = 0; clock = 0; arrival = 1; previous = phase; since = 10
            pose = CreaturePose(phase, clock: 0)
        } else {
            self.time = time
            clock = motion.clock(in: phase, at: time)
            arrival = motion.progress(at: time)
            previous = motion.from
            since = time - motion.changedAt
            pose = motion.pose(in: phase, at: time)
        }
    }

    private let neckJoint = CGPoint(x: 140, y: 192)

    private func lineStyle(_ width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
    }

    /// The little bow after "Yes?": down and back up, once, just after the brows lift.
    private var nodDip: CGFloat {
        guard phase == .heard, !still else { return 0 }
        let t = min(1, max(0, (since - 0.2) / 0.45))
        return CGFloat(2.5 * sin(t * .pi))
    }

    /// The glint that runs over the lapel pin on "Yes?".
    private var glint: Double {
        guard phase == .heard else { return 0 }
        if still { return 0.7 }
        let t = min(1, max(0, (since - 0.1) / 0.8))
        return sin(t * .pi)
    }

    /// How far the mouth is open, 0 to 1.
    private var mouthOpen: CGFloat {
        let chatter = still ? 0.35 : 0.2 + 0.2 * CGFloat(sin(time * 12))
        return CGFloat(pose.talk) * min(1, max(level, chatter))
    }

    func paint(_ ctx: inout GraphicsContext) {
        // The comic panel: cream paper with a thin ink border. Everything but the speech tail stays inside it.
        ctx.fill(Figure.panel, with: .color(Theme.highlight))
        var page = ctx
        page.clip(to: Figure.panel)
        if arrival < 1 { drawAura(page, previous, fade: 1 - arrival) }
        drawAura(page, phase, fade: arrival)
        if pose.glow > 0.01 { drawThoughtRings(page) }
        drawEmphasis(page)

        var body = page
        let breath = 1 + 0.016 * sin(time * 1.2) * pose.sleepy
        body.translateBy(x: 140, y: 280)
        body.scaleBy(x: 1 + (breath - 1) * 0.5, y: breath)
        body.translateBy(x: -140, y: -280)
        body.translateBy(x: 0, y: CGFloat(sin(clock * 1.1) * 1.2 * (1 - pose.sleepy)))

        drawNeck(body)
        drawCoat(body)

        var head = body
        head.translateBy(x: 0, y: nodDip - CGFloat(pose.lift))
        head.translateBy(x: neckJoint.x, y: neckJoint.y)
        head.rotate(by: .degrees(pose.tilt))
        head.translateBy(x: -neckJoint.x, y: -neckJoint.y)

        drawHead(head)
        var features = head
        features.translateBy(x: 0, y: CGFloat(pose.bow) * 3)
        drawEye(features, at: Figure.eyes[0])
        drawEye(features, at: Figure.eyes[1])
        drawBrows(features)
        drawNose(features)
        drawMouth(features)
        drawHairFront(head)
        if pose.spectacles > 0.01 { drawSpectacles(features) }

        if phase == .sleeping {
            var z = page
            z.opacity = arrival
            drawSleepyZ(z)
        }
        ctx.stroke(Figure.panel, with: .color(Theme.outline), lineWidth: 3)
        if phase == .speaking { drawSpeechTail(ctx) }
    }

    // MARK: behind him

    /// A soft tint of the state's colour on the paper, so the page glows rather than the sky.
    private func drawAura(_ ctx: GraphicsContext, _ p: Assistant.Phase, fade: Double) {
        let strength: Double
        switch p {
        case .sleeping: strength = 0.1
        case .thinking: strength = 0.3 + 0.06 * sin(clock * 1.2)
        default: strength = 0.24 + Double(level) * 0.2
        }
        let radius = 140 + level * 10
        let center = CGPoint(x: 140, y: 128)
        var aura = ctx
        aura.opacity = strength * fade
        aura.fill(Path(ellipseIn: Figure.circle(center, radius)),
                  with: .radialGradient(Figure.aura(p), center: center, startRadius: 20, endRadius: radius))
    }

    /// Thinking: ink-blue rings that widen slowly out from behind his head and fade.
    private func drawThoughtRings(_ ctx: GraphicsContext) {
        let center = CGPoint(x: 140, y: 108)
        for i in 0..<3 {
            let f = fract(clock * 0.25 + Double(i) / 3)
            let r = 78 + CGFloat(f) * 62
            ctx.stroke(Path(ellipseIn: Figure.circle(center, r)),
                       with: .color(Theme.thinking.opacity(0.9 * sin(f * .pi) * pose.glow)), lineWidth: 2.4)
        }
    }

    /// Short ink action lines: a burst either side of his head on "Yes?", and a few flicks by the raised brow while he thinks.
    private func drawEmphasis(_ ctx: GraphicsContext) {
        let heardShow = phase == .heard ? (still ? 1 : min(1, since / 0.12)) : 0
        if heardShow > 0.01 {
            var c = ctx
            c.opacity = heardShow
            c.stroke(Figure.heardBurst, with: .color(Theme.outline), style: lineStyle(3.5))
        }
        if phase == .thinking {
            var c = ctx
            c.opacity = arrival * (0.65 + 0.35 * sin(clock * 2.4))
            c.stroke(Figure.thinkFlicks, with: .color(Theme.outline), style: lineStyle(3.2))
        }
    }

    /// Speaking: the tail of a speech bubble poking out of the panel's lower right, breathing with his voice.
    private func drawSpeechTail(_ ctx: GraphicsContext) {
        var c = ctx
        c.opacity = arrival
        let len = 13 + level * 6
        var tail = Path()
        tail.move(to: CGPoint(x: 182, y: Figure.panelBottom - 1))
        tail.addLine(to: CGPoint(x: 172, y: Figure.panelBottom + len))
        tail.addLine(to: CGPoint(x: 200, y: Figure.panelBottom - 1))
        c.fill(tail, with: .color(Theme.highlight))
        var edge = Path()
        edge.move(to: CGPoint(x: 182, y: Figure.panelBottom))
        edge.addLine(to: CGPoint(x: 172, y: Figure.panelBottom + len))
        edge.addLine(to: CGPoint(x: 200, y: Figure.panelBottom))
        c.stroke(edge, with: .color(Theme.outline), style: lineStyle(3))
    }


    // MARK: the body

    private func drawNeck(_ ctx: GraphicsContext) {
        ctx.fill(Figure.neck, with: .color(Theme.skin))
        var shade = ctx
        shade.clip(to: Figure.neck)
        shade.fill(Path(CGRect(x: 121, y: 150, width: 17, height: 60)), with: .color(.clear))
        shade.fill(Path(ellipseIn: CGRect(x: 108, y: 156, width: 64, height: 40)), with: .color(Theme.skinShade))
        shade.fill(Figure.neckDots, with: .color(Theme.outline.opacity(0.3)))
        ctx.stroke(Figure.neck, with: .color(Theme.outline), lineWidth: 3.5)
    }

    private func drawCoat(_ ctx: GraphicsContext) {
        ctx.fill(Figure.coat, with: .color(Theme.coat))
        // Halftone sheen in the shadow of the coat, either side of the waistcoat.
        var sheen = ctx
        sheen.clip(to: Figure.coat)
        sheen.fill(Figure.coatDots, with: .color(Theme.mutedText.opacity(0.45)))
        ctx.stroke(Figure.coat, with: .color(Theme.outline), lineWidth: 7)

        ctx.fill(Figure.waistcoat, with: .color(Theme.waistcoat))
        ctx.fill(Figure.shirtFront, with: .color(Theme.shirt))
        ctx.stroke(Figure.shirtFront, with: .color(Theme.outline), style: lineStyle(3))
        for y: CGFloat in [246, 257] {
            ctx.fill(Path(ellipseIn: Figure.circle(CGPoint(x: 140, y: y), 3.6)), with: .color(Theme.accent))
            ctx.stroke(Path(ellipseIn: Figure.circle(CGPoint(x: 140, y: y), 3.6)), with: .color(Theme.outline), lineWidth: 1.6)
        }

        for lapel in Figure.lapels {
            ctx.fill(lapel, with: .color(Theme.lapelSheen))
            ctx.stroke(lapel, with: .color(Theme.outline), style: lineStyle(3.5))
        }

        // The pocket square in his breast pocket.
        ctx.fill(Figure.pocketSquare, with: .color(Theme.shirt))
        ctx.stroke(Figure.pocketSquare, with: .color(Theme.outline), style: lineStyle(2.4))
        ctx.stroke(Figure.pocketWelt, with: .color(Theme.mutedText.opacity(0.6)), style: lineStyle(2.4))

        // The wing collar and bow tie.
        ctx.fill(Figure.collar, with: .color(Theme.shirt))
        ctx.stroke(Figure.collar, with: .color(Theme.outline), style: lineStyle(3))
        for wing in Figure.collarWings {
            ctx.fill(wing, with: .color(Theme.shirt))
            ctx.stroke(wing, with: .color(Theme.outline), style: lineStyle(2.4))
        }
        ctx.fill(Figure.bowTie, with: .color(Theme.bowTie))
        ctx.stroke(Figure.bowTie, with: .color(Theme.outline), style: lineStyle(2.4))
        ctx.stroke(Figure.bowTieFolds, with: .color(Theme.mutedText.opacity(0.7)), style: lineStyle(1.4))
        ctx.fill(Path(roundedRect: CGRect(x: 135.5, y: 201, width: 9, height: 9), cornerRadius: 2.5), with: .color(Theme.lapelSheen))
        ctx.stroke(Path(roundedRect: CGRect(x: 135.5, y: 201, width: 9, height: 9), cornerRadius: 2.5), with: .color(Theme.outline), lineWidth: 1.6)

        drawLapelPin(ctx)
    }


    private func drawLapelPin(_ ctx: GraphicsContext) {
        let c = Figure.pin
        ctx.fill(Path(ellipseIn: Figure.circle(c, 3.6)), with: .color(Theme.brassShade))
        ctx.fill(Path(ellipseIn: Figure.circle(CGPoint(x: c.x - 0.4, y: c.y - 0.4), 2.7)), with: .color(Theme.accent))
        ctx.fill(Path(ellipseIn: Figure.circle(CGPoint(x: c.x - 1.1, y: c.y - 1.1), 0.9)), with: .color(Theme.shine.opacity(0.8)))
        let g = glint
        guard g > 0.01 else { return }
        var star = ctx
        star.opacity = g
        star.translateBy(x: c.x, y: c.y)
        star.scaleBy(x: 4 + 7 * g, y: 4 + 7 * g)
        star.fill(Figure.sparkle, with: .color(Theme.shine))
    }

    // MARK: the head

    private func drawHead(_ ctx: GraphicsContext) {
        // The hair at the back and sides, then the ears, then the face over both.
        ctx.fill(Figure.hairBack, with: .color(Theme.hairShade))
        ctx.stroke(Figure.hairBack, with: .color(Theme.outline), lineWidth: 7)
        for ear in Figure.ears {
            ctx.fill(ear, with: .color(Theme.skinShade))
            ctx.stroke(ear, with: .color(Theme.outline), lineWidth: 4.5)
        }
        ctx.stroke(Figure.earInner, with: .color(Theme.outline), style: lineStyle(2))

        ctx.fill(Figure.face, with: .color(Theme.skin))
        var face = ctx
        face.clip(to: Figure.face)
        // One cel-shade tone: the side and underside of the face turned from the light, with halftone dots on it.
        face.fill(Figure.faceShadow, with: .color(Theme.skinShade), style: FillStyle(eoFill: true))
        var dots = face
        dots.clip(to: Figure.faceShadow, style: FillStyle(eoFill: true))
        dots.fill(Figure.faceDots, with: .color(Theme.skinLine.opacity(0.55)))
        // Forehead lines deepen as the brows go up.
        let lines = 0.3 + 0.12 * min(4, pose.browLift + pose.browRaise * 0.5)
        face.stroke(Figure.foreheadLines, with: .color(Theme.outline.opacity(lines)), style: lineStyle(1.8))
        face.stroke(Figure.cheekLines, with: .color(Theme.outline.opacity(0.55)), style: lineStyle(1.8))
        ctx.stroke(Figure.face, with: .color(Theme.outline), lineWidth: 7)
    }

    private func drawHairFront(_ ctx: GraphicsContext) {
        ctx.fill(Figure.hairFront, with: .color(Theme.hair))
        var hair = ctx
        hair.clip(to: Figure.hairFront)
        hair.fill(Figure.hairShadow, with: .color(Theme.hairShade), style: FillStyle(eoFill: true))
        hair.stroke(Figure.combLines, with: .color(Theme.outline.opacity(0.5)), style: lineStyle(1.6))
        hair.stroke(Figure.parting, with: .color(Theme.outline), style: lineStyle(2.4))
        hair.stroke(Figure.hairSheen, with: .color(Theme.highlight), style: lineStyle(4))
        ctx.stroke(Figure.hairFront, with: .color(Theme.outline), lineWidth: 7)
    }


    /// 1 is wide open, 0 is shut. Blinks now and then, never in a still pose.
    private var blink: Double {
        guard !still else { return 1 }
        let p = time.truncatingRemainder(dividingBy: 4.3)
        let length = 0.18
        guard p < length else { return 1 }
        return abs(p / (length / 2) - 1)
    }

    private func drawEye(_ ctx: GraphicsContext, at c: CGPoint) {
        let open = CGFloat(min(1, pose.eyeOpen) * blink)
        let w: CGFloat = 10.5
        var crease = Path()
        crease.move(to: CGPoint(x: c.x - 9, y: c.y - 4))
        crease.addQuadCurve(to: CGPoint(x: c.x + 10, y: c.y - 4), control: CGPoint(x: c.x + 1, y: c.y - 11 - open))
        ctx.stroke(crease, with: .color(Theme.outline.opacity(0.45)), style: lineStyle(1.6))
        var bag = Path()
        bag.move(to: CGPoint(x: c.x - 7, y: c.y + 7))
        bag.addQuadCurve(to: CGPoint(x: c.x + 8, y: c.y + 7), control: CGPoint(x: c.x, y: c.y + 10.5))
        ctx.stroke(bag, with: .color(Theme.outline.opacity(0.3)), style: lineStyle(1.4))

        guard open > 0.25 else {
            // Closed: a calm downward arc with a lash line.
            var lid = Path()
            lid.move(to: CGPoint(x: c.x - w, y: c.y))
            lid.addQuadCurve(to: CGPoint(x: c.x + w, y: c.y), control: CGPoint(x: c.x, y: c.y + 4.5))
            ctx.stroke(lid, with: .color(Theme.outline), style: lineStyle(3.2))
            return
        }
        // Heavy lids: a flat upper curve that cuts the top off the iris.
        let up = CGFloat(max(0, -pose.lookY)) * 1.6
        let top = (7 + up) * open, bottom = 6.4 * open
        var upper = Path()
        upper.move(to: CGPoint(x: c.x - w, y: c.y + 0.5))
        upper.addQuadCurve(to: CGPoint(x: c.x + w, y: c.y - 0.5), control: CGPoint(x: c.x + 1, y: c.y - top))
        var eye = upper
        eye.addQuadCurve(to: CGPoint(x: c.x - w, y: c.y + 0.5), control: CGPoint(x: c.x, y: c.y + bottom))
        eye.closeSubpath()
        ctx.fill(eye, with: .color(Theme.shirt))
        var inside = ctx
        inside.clip(to: eye)
        let iris = CGPoint(x: c.x + CGFloat(pose.lookX) * 3.6, y: c.y + CGFloat(pose.lookY) * 2.4)
        inside.fill(Path(ellipseIn: Figure.circle(iris, 4.8)), with: .color(Theme.iris))
        inside.fill(Path(ellipseIn: Figure.circle(iris, 2.1)), with: .color(Theme.outline))
        inside.fill(Path(ellipseIn: Figure.circle(CGPoint(x: iris.x - 1.5, y: iris.y - 1.5), 1.1)), with: .color(Theme.shine))
        ctx.stroke(eye, with: .color(Theme.outline), style: lineStyle(1.6))
        ctx.stroke(upper, with: .color(Theme.outline), style: lineStyle(3.6))
    }

    private func drawBrows(_ ctx: GraphicsContext) {
        let emphasis = Double(level) * pose.talk * 2.5
        for side: CGFloat in [-1, 1] {
            let one = side > 0 ? CGFloat(pose.browRaise) : 0
            let raise = CGFloat(pose.browLift + emphasis) + one
            let inner = CGPoint(x: 140 + side * 9, y: 102 - raise * 0.7)
            let outer = CGPoint(x: 140 + side * 35, y: 103 - raise * 0.55)
            let peak = CGPoint(x: 140 + side * 23, y: 97 - raise - one * 0.4)
            var brow = Path()
            brow.move(to: inner)
            brow.addQuadCurve(to: outer, control: CGPoint(x: peak.x, y: peak.y - 2.5))
            brow.addQuadCurve(to: CGPoint(x: inner.x, y: inner.y + 4.5), control: CGPoint(x: peak.x, y: peak.y + 3.5))
            brow.closeSubpath()
            ctx.fill(brow, with: .color(Theme.brow))
            ctx.stroke(brow, with: .color(Theme.outline), style: lineStyle(2))
        }
    }

    private func drawNose(_ ctx: GraphicsContext) {
        ctx.stroke(Figure.noseSide, with: .color(Theme.outline.opacity(0.75)), style: lineStyle(2.4))
        ctx.fill(Figure.noseShadow, with: .color(Theme.skinShade))
        ctx.stroke(Figure.noseBase, with: .color(Theme.outline), style: lineStyle(2.2))
    }

    private func drawMouth(_ ctx: GraphicsContext) {
        let open = mouthOpen
        if open > 0.03 {
            let h = 2 + open * 11
            var mouth = Path()
            mouth.move(to: CGPoint(x: 129, y: 168))
            mouth.addQuadCurve(to: CGPoint(x: 151, y: 168), control: CGPoint(x: 140, y: 166.5))
            mouth.addQuadCurve(to: CGPoint(x: 129, y: 168), control: CGPoint(x: 140, y: 168 + h * 2))
            mouth.closeSubpath()
            ctx.fill(mouth, with: .color(Theme.mouthInside))
            var teeth = ctx
            teeth.clip(to: mouth)
            teeth.fill(Path(CGRect(x: 128, y: 165, width: 24, height: 4 + open * 1.5)), with: .color(Theme.shirt))
            ctx.stroke(mouth, with: .color(Theme.outline), style: lineStyle(2.6))
        } else {
            ctx.stroke(Figure.mouthClosed, with: .color(Theme.outline), style: lineStyle(2.8))
            ctx.stroke(Figure.lowerLip, with: .color(Theme.skinLine), style: lineStyle(1.8))
        }
        ctx.stroke(Figure.chin, with: .color(Theme.skinLine), style: lineStyle(1.8))

        // The moustache rides up a little as he speaks.
        var stache = ctx
        stache.translateBy(x: 140, y: 160 - open * 1.8)
        stache.scaleBy(x: 1 + open * 0.05, y: 1)
        stache.translateBy(x: -140, y: -160)
        stache.fill(Figure.moustache, with: .color(Theme.moustache))
        stache.stroke(Figure.moustache, with: .color(Theme.outline), style: lineStyle(2.8))
        stache.stroke(Figure.moustacheStrands, with: .color(Theme.hairShade), style: lineStyle(1.4))
    }

    private func drawSpectacles(_ ctx: GraphicsContext) {
        var g = ctx
        g.opacity = pose.spectacles
        g.fill(Figure.lenses, with: .color(Theme.shine.opacity(0.35)))
        g.stroke(Figure.lenses, with: .color(Theme.outline), style: lineStyle(3.4))
        g.stroke(Figure.lenses, with: .color(Theme.accent), style: lineStyle(1.4))
        g.stroke(Figure.spectacleWire, with: .color(Theme.outline), style: lineStyle(2.4))
        g.stroke(Figure.lensGleam, with: .color(Theme.shine), style: lineStyle(1.6))
    }

    /// A small "z" that drifts up beside his head now and then.
    private func drawSleepyZ(_ ctx: GraphicsContext) {
        for i in 0..<2 {
            let p = fract(time * 0.16 + Double(i) / 2)
            var z = ctx
            z.opacity = sin(p * .pi) * 0.95
            z.translateBy(x: 206 + CGFloat(p) * 14, y: 74 - CGFloat(p) * 34)
            z.scaleBy(x: 8 + CGFloat(p) * 5, y: 8 + CGFloat(p) * 5)
            z.stroke(Figure.zGlyph, with: .color(Theme.outline), style: lineStyle(0.28))
        }
    }


    private func fract(_ x: Double) -> Double { x - floor(x) }
}

/// The butler's fixed shapes, built once, on the 280×280 canvas with y pointing down.
private enum Figure {
    static let eyes = [CGPoint(x: 118, y: 114), CGPoint(x: 162, y: 114)]
    static let pin = CGPoint(x: 186, y: 228)

    private static let auras: [Gradient] = [Theme.accent, Theme.accent, Theme.thinking, Theme.speaking]
        .map { Gradient(colors: [$0, $0.opacity(0)]) }
    static func aura(_ phase: Assistant.Phase) -> Gradient {
        switch phase {
        case .sleeping, .listening: return auras[0]
        case .heard: return auras[1]
        case .thinking: return auras[2]
        case .speaking: return auras[3]
        }
    }

    static func circle(_ c: CGPoint, _ r: CGFloat) -> CGRect { CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2) }
    static func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    /// `path` and its mirror image across the canvas's centre line.
    static func both(_ path: Path) -> [Path] {
        [path, path.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 280, ty: 0))]
    }
    static func symmetric(_ path: Path) -> Path {
        var p = path
        p.addPath(path.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 280, ty: 0)))
        return p
    }

    // MARK: body

    static let neck = Path(roundedRect: CGRect(x: 121, y: 150, width: 38, height: 60), cornerRadius: 8)

    /// The tailcoat's shoulders, from the left edge of the canvas to the right.
    static let coat: Path = {
        var p = Path()
        p.move(to: pt(-4, 284))
        p.addLine(to: pt(-4, 252))
        p.addCurve(to: pt(56, 210), control1: pt(4, 228), control2: pt(28, 214))
        p.addCurve(to: pt(116, 194), control1: pt(84, 206), control2: pt(104, 200))
        p.addLine(to: pt(164, 194))
        p.addCurve(to: pt(224, 210), control1: pt(176, 200), control2: pt(196, 206))
        p.addCurve(to: pt(284, 252), control1: pt(252, 214), control2: pt(276, 228))
        p.addLine(to: pt(284, 284))
        p.closeSubpath()
        return p
    }()
    /// A rim of light along the shoulders, so the coat stands out from the night sky.
    static let shoulders: Path = {
        var p = Path()
        p.move(to: pt(-2, 246))
        p.addCurve(to: pt(56, 211), control1: pt(6, 226), control2: pt(28, 215))
        p.addCurve(to: pt(112, 196), control1: pt(84, 207), control2: pt(100, 201))
        p.move(to: pt(168, 196))
        p.addCurve(to: pt(224, 211), control1: pt(180, 201), control2: pt(196, 207))
        p.addCurve(to: pt(282, 246), control1: pt(252, 215), control2: pt(274, 226))
        return p
    }()
    static let waistcoat: Path = {
        var p = Path()
        p.move(to: pt(110, 198))
        p.addLine(to: pt(170, 198))
        p.addLine(to: pt(178, 284))
        p.addLine(to: pt(102, 284))
        p.closeSubpath()
        return p
    }()
    static let shirtFront: Path = {
        var p = Path()
        p.move(to: pt(117, 198))
        p.addLine(to: pt(163, 198))
        p.addLine(to: pt(140, 252))
        p.closeSubpath()
        return p
    }()
    /// Peaked lapels: each rises from the collar to a point that aims up at the shoulder.
    static let lapels: [Path] = {
        var p = Path()
        p.move(to: pt(117, 196))
        p.addLine(to: pt(103, 208))
        p.addLine(to: pt(96, 207))
        p.addLine(to: pt(76, 204))
        p.addLine(to: pt(86, 222))
        p.addQuadCurve(to: pt(106, 284), control: pt(94, 250))
        p.addLine(to: pt(124, 284))
        p.addQuadCurve(to: pt(117, 196), control: pt(124, 230))
        p.closeSubpath()
        return both(p)
    }()
    static let pocketWelt: Path = {
        var p = Path()
        p.move(to: pt(196, 254))
        p.addLine(to: pt(224, 250))
        return p
    }()
    static let pocketSquare: Path = {
        var p = Path()
        p.move(to: pt(198, 254))
        p.addLine(to: pt(202, 242))
        p.addLine(to: pt(208, 248))
        p.addLine(to: pt(214, 238))
        p.addLine(to: pt(221, 251))
        p.closeSubpath()
        return p
    }()
    static let pocketFolds: Path = {
        var p = Path()
        p.move(to: pt(208, 248))
        p.addLine(to: pt(210, 252))
        p.move(to: pt(214, 238))
        p.addLine(to: pt(215, 251))
        return p
    }()
    /// The stand of the wing collar, round his neck.
    static let collar: Path = {
        var p = Path()
        p.move(to: pt(119, 182))
        p.addQuadCurve(to: pt(123, 204), control: pt(116, 196))
        p.addLine(to: pt(157, 204))
        p.addQuadCurve(to: pt(161, 182), control: pt(164, 196))
        p.addQuadCurve(to: pt(119, 182), control: pt(140, 192))
        p.closeSubpath()
        return p
    }()
    /// The collar's front corners, folded out beside the bow tie.
    static let collarWings: [Path] = {
        var p = Path()
        p.move(to: pt(131, 194))
        p.addLine(to: pt(121, 203))
        p.addLine(to: pt(133, 205))
        p.closeSubpath()
        return both(p)
    }()
    static let bowTie: Path = {
        var p = Path()
        p.move(to: pt(137, 203))
        p.addLine(to: pt(124, 197))
        p.addQuadCurve(to: pt(124, 213), control: pt(120, 205))
        p.addLine(to: pt(137, 208))
        p.closeSubpath()
        return symmetric(p)
    }()
    static let bowTieFolds: Path = {
        var p = Path()
        p.move(to: pt(133, 203))
        p.addLine(to: pt(126, 201))
        p.move(to: pt(133, 208))
        p.addLine(to: pt(127, 210))
        return symmetric(p)
    }()

    // MARK: head

    /// A long, lean face, narrowing to a firm chin.
    static let face: Path = {
        var p = Path()
        p.move(to: pt(140, 64))
        p.addCurve(to: pt(95, 106), control1: pt(112, 64), control2: pt(96, 82))
        p.addCurve(to: pt(105, 160), control1: pt(93, 128), control2: pt(97, 146))
        p.addCurve(to: pt(140, 189), control1: pt(113, 176), control2: pt(124, 189))
        p.addCurve(to: pt(175, 160), control1: pt(156, 189), control2: pt(167, 176))
        p.addCurve(to: pt(185, 106), control1: pt(183, 146), control2: pt(187, 128))
        p.addCurve(to: pt(140, 64), control1: pt(184, 82), control2: pt(168, 64))
        p.closeSubpath()
        return p
    }()
    static let ears: [Path] = both(Path(ellipseIn: CGRect(x: 86, y: 112, width: 15, height: 31)))
    static let earInner: Path = {
        var p = Path()
        p.move(to: pt(92, 118))
        p.addQuadCurve(to: pt(93, 137), control: pt(88, 128))
        return symmetric(p)
    }()
    static let hollows: Path = {
        var p = Path(ellipseIn: CGRect(x: 92, y: 128, width: 20, height: 36))
        p.addEllipse(in: CGRect(x: 168, y: 128, width: 20, height: 36))
        p.addEllipse(in: CGRect(x: 104, y: 178, width: 72, height: 30))
        return p
    }()
    static let sockets: Path = symmetric(Path(ellipseIn: CGRect(x: 103, y: 103, width: 30, height: 20)))
    static let foreheadLines: Path = {
        var p = Path()
        p.move(to: pt(124, 84))
        p.addQuadCurve(to: pt(156, 84), control: pt(140, 81))
        p.move(to: pt(128, 90))
        p.addQuadCurve(to: pt(152, 90), control: pt(140, 87.5))
        return p
    }()
    /// From the wings of the nose to the corners of the mouth.
    static let cheekLines: Path = {
        var p = Path()
        p.move(to: pt(129, 145))
        p.addQuadCurve(to: pt(121, 174), control: pt(119, 158))
        return symmetric(p)
    }()
    static let noseSide: Path = {
        var p = Path()
        p.move(to: pt(135, 110))
        p.addQuadCurve(to: pt(132, 144), control: pt(132, 128))
        return p
    }()
    static let noseShadow = Path(ellipseIn: CGRect(x: 131, y: 149, width: 18, height: 5))
    static let noseBase: Path = {
        var p = Path()
        p.move(to: pt(131, 142))
        p.addQuadCurve(to: pt(134, 150), control: pt(126, 148))
        p.move(to: pt(149, 142))
        p.addQuadCurve(to: pt(146, 150), control: pt(154, 148))
        p.move(to: pt(134, 150))
        p.addQuadCurve(to: pt(146, 150), control: pt(140, 153))
        return p
    }()
    static let mouthClosed: Path = {
        var p = Path()
        p.move(to: pt(130, 170))
        p.addQuadCurve(to: pt(150, 169.5), control: pt(140, 171.5))
        return p
    }()
    static let lowerLip: Path = {
        var p = Path()
        p.move(to: pt(134, 175))
        p.addQuadCurve(to: pt(146, 175), control: pt(140, 177))
        return p
    }()
    static let chin: Path = {
        var p = Path()
        p.move(to: pt(133, 182))
        p.addQuadCurve(to: pt(147, 182), control: pt(140, 184.5))
        return p
    }()
    /// A trim moustache: two neat wings from the middle of his lip.
    static let moustache: Path = {
        var p = Path()
        p.move(to: pt(140, 155))
        p.addQuadCurve(to: pt(121, 158), control: pt(131, 152))
        p.addQuadCurve(to: pt(114, 168), control: pt(115, 160))
        p.addQuadCurve(to: pt(128, 165), control: pt(120, 167))
        p.addQuadCurve(to: pt(140, 163), control: pt(134, 162))
        p.closeSubpath()
        return symmetric(p)
    }()
    static let moustacheStrands: Path = {
        var p = Path()
        p.move(to: pt(134, 157))
        p.addQuadCurve(to: pt(124, 163), control: pt(127, 158))
        p.move(to: pt(128, 157))
        p.addQuadCurve(to: pt(119, 164), control: pt(121, 159))
        return symmetric(p)
    }()

    // MARK: hair

    /// The back and sides: short, above the ears.
    static let hairBack: Path = {
        var p = Path()
        p.move(to: pt(93, 126))
        p.addCurve(to: pt(140, 36), control1: pt(84, 74), control2: pt(100, 36))
        p.addCurve(to: pt(187, 126), control1: pt(180, 36), control2: pt(196, 74))
        p.closeSubpath()
        return p
    }()
    /// The top, combed back from a parting on his right (the viewer's left), with short sideburns.
    static let hairFront: Path = {
        var p = Path()
        p.move(to: pt(93, 116))
        p.addCurve(to: pt(140, 37), control1: pt(85, 72), control2: pt(100, 37))
        p.addCurve(to: pt(188, 118), control1: pt(180, 37), control2: pt(196, 72))
        p.addQuadCurve(to: pt(183, 118), control: pt(186, 122))
        p.addQuadCurve(to: pt(181, 92), control: pt(183, 102))
        p.addQuadCurve(to: pt(146, 70), control: pt(174, 70))
        p.addQuadCurve(to: pt(113, 77), control: pt(126, 66))
        p.addQuadCurve(to: pt(98, 116), control: pt(100, 86))
        p.addQuadCurve(to: pt(93, 116), control: pt(95, 120))
        p.closeSubpath()
        return p
    }()
    static let parting: Path = {
        var p = Path()
        p.move(to: pt(113, 77))
        p.addQuadCurve(to: pt(120, 36), control: pt(112, 54))
        return p
    }()
    static let combLines: Path = {
        var p = Path()
        // Right of the parting: swept up and back over the crown.
        for i in 0..<5 {
            let x = 124 + CGFloat(i) * 12
            p.move(to: pt(x, 72 + CGFloat(i) * 1.5))
            p.addQuadCurve(to: pt(x + 10 + CGFloat(i) * 3, 38 + CGFloat(i) * 5), control: pt(x - 2, 52))
        }
        // Left of the parting: smoothed down to the side.
        p.move(to: pt(110, 50))
        p.addQuadCurve(to: pt(97, 96), control: pt(99, 64))
        p.move(to: pt(115, 44))
        p.addQuadCurve(to: pt(103, 92), control: pt(104, 60))
        return p
    }()
    static let hairSheen: Path = {
        var p = Path()
        p.move(to: pt(132, 46))
        p.addQuadCurve(to: pt(172, 60), control: pt(156, 42))
        return p
    }()

    // MARK: spectacles

    /// Half-moon lenses: flat along the top, round below, low on the nose.
    static let lenses: Path = {
        var p = Path()
        p.move(to: pt(107, 116))
        p.addLine(to: pt(129, 116))
        p.addQuadCurve(to: pt(107, 116), control: pt(118, 134))
        p.closeSubpath()
        return symmetric(p)
    }()
    static let spectacleWire: Path = {
        var p = Path()
        p.move(to: pt(129, 117))
        p.addQuadCurve(to: pt(151, 117), control: pt(140, 112))
        p.move(to: pt(107, 116))
        p.addLine(to: pt(94, 118))
        p.move(to: pt(173, 116))
        p.addLine(to: pt(186, 118))
        return p
    }()
    static let lensGleam: Path = {
        var p = Path()
        p.move(to: pt(111, 119))
        p.addLine(to: pt(115, 119))
        p.move(to: pt(155, 119))
        p.addLine(to: pt(159, 119))
        return p
    }()

    // MARK: small marks

    /// A four-point twinkle of radius 1.
    static let sparkle: Path = {
        var p = Path()
        let c = CGPoint.zero
        p.move(to: pt(0, -1))
        p.addQuadCurve(to: pt(1, 0), control: c)
        p.addQuadCurve(to: pt(0, 1), control: c)
        p.addQuadCurve(to: pt(-1, 0), control: c)
        p.addQuadCurve(to: pt(0, -1), control: c)
        p.closeSubpath()
        return p
    }()
    /// A "z" one unit tall, centred on the origin.
    static let zGlyph: Path = {
        var p = Path()
        p.move(to: pt(-0.4, -0.5))
        p.addLine(to: pt(0.4, -0.5))
        p.addLine(to: pt(-0.4, 0.5))
        p.addLine(to: pt(0.4, 0.5))
        return p
    }()

    // MARK: comic furniture

    static let panelBottom: CGFloat = 262
    /// The comic panel the butler is drawn in.
    static let panel = Path(roundedRect: CGRect(x: 12, y: 12, width: 256, height: panelBottom - 12), cornerRadius: 16)

    /// Ben-Day dots: a staggered grid of small circles over `rect`, built once.
    static func dots(_ rect: CGRect, pitch: CGFloat = 5, radius: CGFloat = 1.25) -> Path {
        var p = Path()
        var row = 0
        var y = rect.minY
        while y <= rect.maxY {
            var x = rect.minX + (row % 2 == 0 ? 0 : pitch / 2)
            while x <= rect.maxX {
                p.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                x += pitch
            }
            y += pitch * 0.866
            row += 1
        }
        return p
    }
    static let faceDots = dots(CGRect(x: 90, y: 60, width: 100, height: 135))
    static let neckDots = dots(CGRect(x: 118, y: 150, width: 44, height: 50))
    static let coatDots = dots(CGRect(x: 0, y: 244, width: 280, height: 40), pitch: 7, radius: 1.7)

    /// Face shadow (fill with even-odd): the face turned from a light at the upper left.
    static let faceShadow: Path = {
        var p = Path(CGRect(x: 80, y: 50, width: 120, height: 150))
        p.addEllipse(in: CGRect(x: 80, y: 40, width: 94, height: 128))
        return p
    }()
    /// The hair's shadow, the same way.
    static let hairShadow: Path = {
        var p = Path(CGRect(x: 80, y: 30, width: 120, height: 100))
        p.addEllipse(in: CGRect(x: 62, y: 6, width: 124, height: 112))
        return p
    }()

    /// Three action lines either side of his head.
    static let heardBurst: Path = {
        var p = Path()
        let c = CGPoint(x: 140, y: 112)
        for deg in [-26.0, 0.0, 26.0] {
            let a = deg * .pi / 180
            let inner: CGFloat = 104, outer: CGFloat = 122
            p.move(to: pt(c.x + inner * cos(a), c.y + inner * sin(a)))
            p.addLine(to: pt(c.x + outer * cos(a), c.y + outer * sin(a)))
        }
        return symmetric(p)
    }()
    /// A few flicks up and to the right of the raised brow.
    static let thinkFlicks: Path = {
        var p = Path()
        for (i, deg) in [-62.0, -40.0, -18.0].enumerated() {
            let a = deg * .pi / 180
            let c = pt(184, 84)
            let inner: CGFloat = 40 + CGFloat(i) * 2, outer: CGFloat = 54 + CGFloat(i) * 3
            p.move(to: pt(c.x + inner * cos(a), c.y + inner * sin(a)))
            p.addLine(to: pt(c.x + outer * cos(a), c.y + outer * sin(a)))
        }
        return p
    }()
}
