import SwiftUI

/// Alfred's face: an elderly English butler in a dark, dramatic comic-book style (heavy ink, flat
/// shadow shapes, a little halftone), head and shoulders in his black tailcoat, against a night city of
/// deco towers under a pale moon. His pose shows the state; his mouth and moustache follow your voice.
/// Poses blend over a moment when the state changes.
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

    private let neckJoint = CGPoint(x: 140, y: 192)

    private func lineStyle(_ width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
    }

    private var nodDip: CGFloat {
        guard phase == .heard, !still else { return 0 }
        let t = min(1, max(0, (since - 0.2) / 0.45))
        return CGFloat(2.5 * sin(t * .pi))
    }

    private var glint: Double {
        guard phase == .heard else { return 0 }
        if still { return 0.7 }
        let t = min(1, max(0, (since - 0.1) / 0.8))
        return sin(t * .pi)
    }

    private var mouthOpen: CGFloat {
        let chatter = still ? 0.35 : 0.2 + 0.2 * CGFloat(sin(time * 12))
        return CGFloat(pose.talk) * min(1, max(level, chatter))
    }

    func paint(_ ctx: inout GraphicsContext) {
        // 1. Night city panel: deep blue sky, a pale moon, deco towers with lit windows, fine grain
        ctx.fill(Figure.panel, with: .color(Palette.panelEdge))
        var page = ctx
        page.clip(to: Figure.panel)
        page.fill(
            Figure.panel,
            with: .linearGradient(
                Gradient(colors: [Palette.skyTop, Palette.skyMid, Palette.skyLow]),
                startPoint: CGPoint(x: 140, y: 12),
                endPoint: CGPoint(x: 140, y: 210)
            )
        )
        page.fill(
            Path(ellipseIn: Figure.circle(Figure.moon, 34)),
            with: .radialGradient(
                Gradient(colors: [Palette.moonGlow.opacity(0.4), Palette.moonGlow.opacity(0)]),
                center: Figure.moon, startRadius: 10, endRadius: 34
            )
        )
        page.fill(Path(ellipseIn: Figure.circle(Figure.moon, 12)), with: .color(Palette.moon))
        page.fill(Figure.farTowers, with: .color(Palette.towerFar))
        page.fill(Figure.farWindows, with: .color(Palette.windowFar))
        page.fill(Figure.nearTowers, with: .color(Palette.towerNear))
        page.fill(Figure.nearWindows, with: .color(Palette.windowNear))
        page.fill(Figure.grain, with: .color(Palette.ink.opacity(0.35)))

        // State auras & thought effects
        if arrival < 1 { drawAura(page, previous, fade: 1 - arrival) }
        drawAura(page, phase, fade: arrival)
        if pose.glow > 0.01 { drawThoughtRings(page) }
        drawEmphasis(page)

        // 2. Animated body (breathing & idle sway)
        var body = page
        let breath = 1 + 0.016 * sin(time * 1.2) * pose.sleepy
        body.translateBy(x: 140, y: 280)
        body.scaleBy(x: 1 + (breath - 1) * 0.5, y: breath)
        body.translateBy(x: -140, y: -280)
        body.translateBy(x: 0, y: CGFloat(sin(clock * 1.1) * 1.2 * (1 - pose.sleepy)))

        drawNeck(body)
        drawCoat(body)

        // 3. Animated head & facial features
        var head = body
        head.translateBy(x: 0, y: nodDip - CGFloat(pose.lift))
        head.translateBy(x: neckJoint.x, y: neckJoint.y)
        head.rotate(by: .degrees(pose.tilt))
        head.translateBy(x: -neckJoint.x, y: -neckJoint.y)

        drawHead(head)

        var features = head
        features.translateBy(x: 0, y: CGFloat(pose.bow) * 3)
        drawEye(features, at: Figure.eyes[0], isLitSide: true)
        drawEye(features, at: Figure.eyes[1], isLitSide: false)
        drawBrows(features)
        drawNose(features)
        drawMouth(features)
        drawHairFront(head)
        if pose.spectacles > 0.01 { drawSpectacles(features) }

        // Sleeping 'Z' glyphs
        if phase == .sleeping {
            var z = page
            z.opacity = arrival
            drawSleepyZ(z)
        }

        // Panel borders: gold accent inner stroke + heavy 3 pt ink outer line
        ctx.stroke(Figure.panelInner, with: .color(Theme.accent.opacity(0.9)), style: lineStyle(1.5))
        ctx.stroke(Figure.panel, with: .color(Palette.ink), style: lineStyle(3.0))

        if phase == .speaking { drawSpeechTail(ctx) }
    }

    // MARK: - State Cues & Ambient Effects

    private func drawAura(_ ctx: GraphicsContext, _ p: Assistant.Phase, fade: Double) {
        let strength: Double
        switch p {
        case .sleeping: strength = 0.08
        case .thinking: strength = 0.32 + 0.08 * sin(clock * 1.2)
        default: strength = 0.22 + Double(level) * 0.22
        }
        let radius = 138 + level * 12
        let center = CGPoint(x: 140, y: 122)
        var aura = ctx
        aura.opacity = strength * fade
        aura.fill(
            Path(ellipseIn: Figure.circle(center, radius)),
            with: .radialGradient(Figure.aura(p), center: center, startRadius: 18, endRadius: radius)
        )
    }

    private func drawThoughtRings(_ ctx: GraphicsContext) {
        let center = CGPoint(x: 140, y: 104)
        for i in 0..<3 {
            let f = fract(clock * 0.25 + Double(i) / 3.0)
            let r = 74 + CGFloat(f) * 64
            ctx.stroke(
                Path(ellipseIn: Figure.circle(center, r)),
                with: .color(Theme.thinking.opacity(0.85 * sin(f * .pi) * pose.glow)),
                style: lineStyle(2.2)
            )
        }
    }

    private func drawEmphasis(_ ctx: GraphicsContext) {
        let heardShow = phase == .heard ? (still ? 1 : min(1, since / 0.12)) : 0
        if heardShow > 0.01 {
            var c = ctx
            c.opacity = heardShow
            c.stroke(Figure.heardBurst, with: .color(Theme.accent), style: lineStyle(4.2))
            c.stroke(Figure.heardBurst, with: .color(Palette.ink), style: lineStyle(2.4))
        }
        if phase == .thinking {
            var c = ctx
            c.opacity = arrival * (0.65 + 0.35 * sin(clock * 2.4))
            c.stroke(Figure.thinkFlicks, with: .color(Theme.thinking), style: lineStyle(3.5))
            c.stroke(Figure.thinkFlicks, with: .color(Palette.ink), style: lineStyle(2.0))
        }
    }

    private func drawSpeechTail(_ ctx: GraphicsContext) {
        var c = ctx
        c.opacity = arrival
        let len = 14 + level * 7
        var tail = Path()
        tail.move(to: CGPoint(x: 180, y: Figure.panelBottom - 1))
        tail.addLine(to: CGPoint(x: 168, y: Figure.panelBottom + len))
        tail.addLine(to: CGPoint(x: 202, y: Figure.panelBottom - 1))
        tail.closeSubpath()
        c.fill(tail, with: .color(Palette.panelEdge))
        var edge = Path()
        edge.move(to: CGPoint(x: 180, y: Figure.panelBottom))
        edge.addLine(to: CGPoint(x: 168, y: Figure.panelBottom + len))
        edge.addLine(to: CGPoint(x: 202, y: Figure.panelBottom))
        c.stroke(edge, with: .color(Palette.ink), style: lineStyle(3.0))
    }

    // MARK: - Body & Suit Drawing

    private func drawNeck(_ ctx: GraphicsContext) {
        // Base lit skin
        ctx.fill(Figure.neck, with: .color(Palette.skinLit))

        // Spot black cast shadow from angular jaw onto the right and upper neck
        var shade = ctx
        shade.clip(to: Figure.neck)
        shade.fill(Figure.neckShadow, with: .color(Palette.skinShadow))
        shade.fill(Figure.neckCoreShadow, with: .color(Palette.skinCore))
        shade.fill(Figure.neckDots, with: .color(Palette.skinCore.opacity(0.25)))

        ctx.stroke(Figure.neck, with: .color(Palette.ink), style: lineStyle(4.5))
    }

    private func drawCoat(_ ctx: GraphicsContext) {
        // Tailcoat base
        ctx.fill(Figure.coat, with: .color(Palette.coat))

        // Cloth shadow spot black on the right (shadow) side
        var coatShade = ctx
        coatShade.clip(to: Figure.coat)
        coatShade.fill(Figure.coatShadowShape, with: .color(Palette.clothShadow))
        coatShade.fill(Figure.coatDots, with: .color(Palette.panelLight.opacity(0.12)))

        // Lit edge highlight on left shoulder
        ctx.stroke(Figure.coatLitEdge, with: .color(Palette.coatHighlight), style: lineStyle(2.4))
        // Cold rim light on shadow side shoulder
        ctx.stroke(Figure.shoulderRim, with: .color(Palette.coldRim), style: lineStyle(1.8))
        // Heavy contour ink
        ctx.stroke(Figure.coat, with: .color(Palette.ink), style: lineStyle(4.8))

        // Waistcoat
        ctx.fill(Figure.waistcoat, with: .color(Palette.waistcoat))
        var wc = ctx
        wc.clip(to: Figure.waistcoat)
        wc.fill(Figure.waistcoatShadowShape, with: .color(Palette.waistcoatShadow))
        ctx.stroke(Figure.waistcoat, with: .color(Palette.ink), style: lineStyle(2.8))

        // Shirt Front
        ctx.fill(Figure.shirtFront, with: .color(Palette.shirtLit))
        var sf = ctx
        sf.clip(to: Figure.shirtFront)
        sf.fill(Figure.shirtFrontShadow, with: .color(Palette.shirtShadow))
        ctx.stroke(Figure.shirtFront, with: .color(Palette.ink), style: lineStyle(2.6))

        // Stud buttons in gold Theme.accent
        for y: CGFloat in [245, 258] {
            let center = CGPoint(x: 139, y: y)
            ctx.fill(Path(ellipseIn: Figure.circle(center, 3.4)), with: .color(Theme.accent))
            ctx.stroke(Path(ellipseIn: Figure.circle(center, 3.4)), with: .color(Palette.ink), style: lineStyle(1.6))
        }

        // Angular Peaked Lapels
        ctx.fill(Figure.lapelLeft, with: .color(Palette.coat))
        ctx.fill(Figure.lapelRight, with: .color(Palette.clothShadow))
        ctx.stroke(Figure.lapelLeftEdge, with: .color(Palette.coatHighlight), style: lineStyle(2.0))
        ctx.stroke(Figure.lapelLeft, with: .color(Palette.ink), style: lineStyle(3.4))
        ctx.stroke(Figure.lapelRight, with: .color(Palette.ink), style: lineStyle(3.4))

        // Pocket Square (Linen with gold Theme.accent edge)
        ctx.fill(Figure.pocketSquare, with: .color(Palette.shirtLit))
        var ps = ctx
        ps.clip(to: Figure.pocketSquare)
        ps.fill(Figure.pocketSquareShadow, with: .color(Palette.shirtShadow))
        ctx.stroke(Figure.pocketSquareEdge, with: .color(Theme.accent), style: lineStyle(1.8))
        ctx.stroke(Figure.pocketSquare, with: .color(Palette.ink), style: lineStyle(2.2))
        ctx.stroke(Figure.pocketWelt, with: .color(Palette.ink), style: lineStyle(2.6))

        // Wing Collar
        ctx.fill(Figure.collar, with: .color(Palette.shirtLit))
        var col = ctx
        col.clip(to: Figure.collar)
        col.fill(Figure.collarShadow, with: .color(Palette.shirtShadow))
        ctx.stroke(Figure.collar, with: .color(Palette.ink), style: lineStyle(3.0))

        for (i, wing) in Figure.collarWings.enumerated() {
            ctx.fill(wing, with: .color(i == 0 ? Palette.shirtLit : Palette.shirtShadow))
            ctx.stroke(wing, with: .color(Palette.ink), style: lineStyle(2.2))
        }

        // Black Bow Tie with graphic angular knot
        ctx.fill(Figure.bowTie, with: .color(Palette.bowTie))
        ctx.stroke(Figure.bowTieHighlight, with: .color(Palette.bowTieHighlight), style: lineStyle(1.8))
        ctx.stroke(Figure.bowTie, with: .color(Palette.ink), style: lineStyle(2.6))
        ctx.fill(Figure.bowTieKnot, with: .color(Palette.bowTie))
        ctx.stroke(Figure.bowTieKnot, with: .color(Palette.ink), style: lineStyle(2.0))

        drawLapelPin(ctx)
    }

    private func drawLapelPin(_ ctx: GraphicsContext) {
        let c = Figure.pin
        ctx.fill(Path(ellipseIn: Figure.circle(c, 3.8)), with: .color(Palette.ink))
        ctx.fill(Path(ellipseIn: Figure.circle(c, 3.0)), with: .color(Theme.accent))
        ctx.fill(Path(ellipseIn: Figure.circle(CGPoint(x: c.x - 0.8, y: c.y - 0.8), 1.0)), with: .color(Palette.shine))

        let g = glint
        guard g > 0.01 else { return }
        var star = ctx
        star.opacity = g
        star.translateBy(x: c.x, y: c.y)
        star.scaleBy(x: 4 + 7 * g, y: 4 + 7 * g)
        star.fill(Figure.sparkle, with: .color(Palette.shine))
        star.stroke(Figure.sparkle, with: .color(Theme.accent), style: lineStyle(0.3))
    }

    // MARK: - Head & Facial Features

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

        // Halftone dots on cheek transition
        var dots = face
        dots.clip(to: Figure.faceShadow)
        dots.fill(Figure.faceDots, with: .color(Palette.skinCore.opacity(0.22)))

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
            let h = 2 + open * 11
            var mouth = Path()
            mouth.move(to: CGPoint(x: 128, y: 168))
            mouth.addLine(to: CGPoint(x: 152, y: 168))
            mouth.addLine(to: CGPoint(x: 140, y: 168 + h * 2))
            mouth.closeSubpath()

            ctx.fill(mouth, with: .color(Palette.mouthInside))

            var teeth = ctx
            teeth.clip(to: mouth)
            teeth.fill(Path(CGRect(x: 128, y: 165, width: 24, height: 4 + open * 1.5)), with: .color(Palette.shirtLit))
            teeth.fill(Path(CGRect(x: 139, y: 165, width: 13, height: 4 + open * 1.5)), with: .color(Palette.shirtShadow))

            ctx.stroke(mouth, with: .color(Palette.ink), style: lineStyle(2.6))
        } else {
            // Firm, stern mouth line
            ctx.stroke(Figure.mouthClosed, with: .color(Palette.ink), style: lineStyle(3.0))
            ctx.stroke(Figure.lowerLip, with: .color(Palette.ink.opacity(0.7)), style: lineStyle(1.8))
        }

        ctx.stroke(Figure.chin, with: .color(Palette.ink.opacity(0.65)), style: lineStyle(2.0))

        // Moustache rides up subtly during speech
        var stache = ctx
        stache.translateBy(x: 140, y: 160 - open * 1.8)
        stache.scaleBy(x: 1 + open * 0.05, y: 1)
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
        g.stroke(Figure.lenses, with: .color(Palette.ink), style: lineStyle(3.4))
        g.stroke(Figure.lenses, with: .color(Theme.accent), style: lineStyle(1.5))
        g.stroke(Figure.spectacleWire, with: .color(Palette.ink), style: lineStyle(2.4))
        g.stroke(Figure.spectacleWire, with: .color(Theme.accent), style: lineStyle(1.2))
        g.stroke(Figure.lensGleam, with: .color(Palette.shine), style: lineStyle(1.8))
    }

    private func drawSleepyZ(_ ctx: GraphicsContext) {
        for i in 0..<2 {
            let p = fract(time * 0.16 + Double(i) / 2.0)
            var z = ctx
            z.opacity = sin(p * .pi) * 0.95
            z.translateBy(x: 206 + CGFloat(p) * 14, y: 74 - CGFloat(p) * 34)
            z.scaleBy(x: 8 + CGFloat(p) * 5, y: 8 + CGFloat(p) * 5)
            z.stroke(Figure.zGlyph, with: .color(Palette.coldRim), style: lineStyle(0.38))
            z.stroke(Figure.zGlyph, with: .color(Palette.ink), style: lineStyle(0.22))
        }
    }

    private func fract(_ x: Double) -> Double { x - floor(x) }
}

// MARK: - Palette Constants

private enum Palette {
    static let ink = Color(rgb: 0x07090F)
    static let panelEdge = Color(rgb: 0x05070D)
    static let panelLight = Color(rgb: 0x1C2A44)
    static let coldRim = Color(rgb: 0x8FB3D9)

    // Night city behind him: deep blue sky, a pale moon, art-deco towers with lit windows
    static let skyTop = Color(rgb: 0x060A16)
    static let skyMid = Color(rgb: 0x172B5E)
    static let skyLow = Color(rgb: 0x3B60B6)
    static let moon = Color(rgb: 0xEAF0FA)
    static let moonGlow = Color(rgb: 0xB7CAF0)
    static let towerFar = Color(rgb: 0x2D4889)
    static let towerNear = Color(rgb: 0x0D1631)
    static let windowFar = Color(rgb: 0x6A8BD0)
    static let windowNear = Color(rgb: 0xA8C0EF)

    // Skin tones: lit, mid, shadow, darkest core
    static let skinLit = Color(rgb: 0xE3BC9A)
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
    static let coat = Color(rgb: 0x0E1117)
    static let coatHighlight = Color(rgb: 0x2A3A5A)
    static let clothShadow = Color(rgb: 0x05070D)
    static let waistcoat = Color(rgb: 0x242D3C)
    static let waistcoatShadow = Color(rgb: 0x0D121B)

    // White wing collar, shirt front & pocket square
    static let shirtLit = Color(rgb: 0xE8ECF2)
    static let shirtShadow = Color(rgb: 0x8C9AB0)
    static let bowTie = Color(rgb: 0x07090F)
    static let bowTieHighlight = Color(rgb: 0x1D2636)

    // Mouth interior
    static let mouthInside = Color(rgb: 0x361317)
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

    // MARK: - Comic Panel & Lighting

    static let panelBottom: CGFloat = 262
    static let panel = Path(roundedRect: CGRect(x: 12, y: 12, width: 256, height: panelBottom - 12), cornerRadius: 16)
    static let panelInner = Path(roundedRect: CGRect(x: 14.5, y: 14.5, width: 251, height: panelBottom - 17), cornerRadius: 13.5)

    /// A pale moon over the city, upper left and clear of his head.
    static let moon = pt(60, 40)

    /// Art-deco towers as (left edge, width, roof height, spire). The far row is lighter and taller,
    /// the near row dark. His head and coat hide the middle of the skyline.
    private static let farSpecs: [(CGFloat, CGFloat, CGFloat, Bool)] = [
        (12, 24, 78, false), (34, 22, 96, false), (52, 28, 66, true), (78, 22, 104, false),
        (182, 24, 88, false), (204, 30, 58, true), (232, 20, 98, false), (250, 22, 76, false),
    ]
    private static let nearSpecs: [(CGFloat, CGFloat, CGFloat, Bool)] = [
        (10, 30, 132, false), (38, 24, 152, true), (60, 32, 118, false), (90, 20, 164, false),
        (172, 22, 150, false), (192, 30, 122, true), (220, 24, 142, false), (242, 30, 112, false),
    ]

    /// Stepped deco silhouettes: a body, a narrower set-back crown and, on some, a spire.
    private static func towers(_ specs: [(CGFloat, CGFloat, CGFloat, Bool)]) -> Path {
        var p = Path()
        for (x, w, top, spire) in specs {
            p.addRect(CGRect(x: x, y: top + 9, width: w, height: panelBottom - top - 9))
            p.addRect(CGRect(x: x + w * 0.18, y: top, width: w * 0.64, height: 10))
            if spire { p.addRect(CGRect(x: x + w / 2 - 1.5, y: top - 16, width: 3, height: 16)) }
        }
        return p
    }

    /// Each tower's window grid, with a fixed, scattered few lit (one in `lit`).
    private static func windows(_ specs: [(CGFloat, CGFloat, CGFloat, Bool)], size: CGSize, lit: Int) -> Path {
        var p = Path()
        for (i, (x, w, top, _)) in specs.enumerated() {
            var row = 0
            var y = top + 16
            while y < panelBottom - 6 {
                var col = 0
                var wx = x + 4
                while wx + size.width < x + w - 3 {
                    if (i &* 7 &+ row &* 13 &+ col &* 5 &+ row &* col) % lit == 0 {
                        p.addRect(CGRect(x: wx, y: y, width: size.width, height: size.height))
                    }
                    wx += size.width + 3
                    col += 1
                }
                y += size.height + 4
                row += 1
            }
        }
        return p
    }

    static let farTowers = towers(farSpecs)
    static let nearTowers = towers(nearSpecs)
    static let farWindows = windows(farSpecs, size: CGSize(width: 1.6, height: 2.4), lit: 6)
    static let nearWindows = windows(nearSpecs, size: CGSize(width: 2.2, height: 3.2), lit: 4)

    /// Fine film grain over the night scene, fixed so frames don't flicker.
    static let grain: Path = {
        var p = Path()
        var seed: UInt32 = 0x2F6B_1D35
        for _ in 0..<1400 {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let x = 12 + CGFloat(seed >> 8 & 0xFFF) / 4096 * 256
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let y = 12 + CGFloat(seed >> 8 & 0xFFF) / 4096 * (panelBottom - 12)
            p.addRect(CGRect(x: x, y: y, width: 0.9, height: 0.9))
        }
        return p
    }()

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

    static let faceDots = dots(CGRect(x: 128, y: 80, width: 62, height: 105), pitch: 5.5, radius: 1.2)
    static let neckDots = dots(CGRect(x: 135, y: 160, width: 25, height: 42), pitch: 5.0, radius: 1.1)
    static let coatDots = dots(CGRect(x: 140, y: 220, width: 140, height: 60), pitch: 7.0, radius: 1.5)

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

    // MARK: - Coat & Suit

    static let coat: Path = {
        var p = Path()
        p.move(to: pt(-4, 284))
        p.addLine(to: pt(-4, 252))
        p.addLine(to: pt(56, 210))
        p.addLine(to: pt(116, 194))
        p.addLine(to: pt(164, 194))
        p.addLine(to: pt(224, 210))
        p.addLine(to: pt(284, 252))
        p.addLine(to: pt(284, 284))
        p.closeSubpath()
        return p
    }()

    static let coatShadowShape: Path = {
        var p = Path()
        p.move(to: pt(140, 194))
        p.addLine(to: pt(164, 194))
        p.addLine(to: pt(224, 210))
        p.addLine(to: pt(284, 252))
        p.addLine(to: pt(284, 284))
        p.addLine(to: pt(148, 284))
        p.closeSubpath()
        return p
    }()

    static let coatLitEdge: Path = {
        var p = Path()
        p.move(to: pt(-2, 248))
        p.addLine(to: pt(56, 208))
        p.addLine(to: pt(114, 193))
        return p
    }()

    static let shoulderRim: Path = {
        var p = Path()
        p.move(to: pt(168, 194))
        p.addLine(to: pt(224, 209))
        p.addLine(to: pt(282, 248))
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

    static let waistcoatShadowShape: Path = {
        var p = Path()
        p.move(to: pt(140, 198))
        p.addLine(to: pt(170, 198))
        p.addLine(to: pt(178, 284))
        p.addLine(to: pt(140, 284))
        p.closeSubpath()
        return p
    }()

    static let shirtFront: Path = {
        var p = Path()
        p.move(to: pt(117, 198))
        p.addLine(to: pt(163, 198))
        p.addLine(to: pt(140, 254))
        p.closeSubpath()
        return p
    }()

    static let shirtFrontShadow: Path = {
        var p = Path()
        p.move(to: pt(140, 198))
        p.addLine(to: pt(163, 198))
        p.addLine(to: pt(140, 254))
        p.closeSubpath()
        return p
    }()

    static let lapelLeft: Path = {
        var p = Path()
        p.move(to: pt(117, 196))
        p.addLine(to: pt(103, 208))
        p.addLine(to: pt(96, 207))
        p.addLine(to: pt(76, 204))
        p.addLine(to: pt(86, 222))
        p.addLine(to: pt(106, 284))
        p.addLine(to: pt(124, 284))
        p.addLine(to: pt(117, 196))
        p.closeSubpath()
        return p
    }()

    static let lapelRight: Path = {
        lapelLeft.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 280, ty: 0))
    }()

    static let lapelLeftEdge: Path = {
        var p = Path()
        p.move(to: pt(103, 208))
        p.addLine(to: pt(96, 207))
        p.addLine(to: pt(76, 204))
        p.addLine(to: pt(86, 222))
        return p
    }()

    static let pocketWelt: Path = {
        var p = Path()
        p.move(to: pt(195, 254))
        p.addLine(to: pt(224, 250))
        return p
    }()

    static let pocketSquare: Path = {
        var p = Path()
        p.move(to: pt(198, 253))
        p.addLine(to: pt(203, 240))
        p.addLine(to: pt(209, 246))
        p.addLine(to: pt(215, 237))
        p.addLine(to: pt(222, 251))
        p.closeSubpath()
        return p
    }()

    static let pocketSquareShadow: Path = {
        var p = Path()
        p.move(to: pt(209, 246))
        p.addLine(to: pt(215, 237))
        p.addLine(to: pt(222, 251))
        p.addLine(to: pt(209, 253))
        p.closeSubpath()
        return p
    }()

    static let pocketSquareEdge: Path = {
        var p = Path()
        p.move(to: pt(198, 253))
        p.addLine(to: pt(203, 240))
        p.addLine(to: pt(209, 246))
        p.addLine(to: pt(215, 237))
        p.addLine(to: pt(222, 251))
        return p
    }()

    static let collar: Path = {
        var p = Path()
        p.move(to: pt(120, 184))
        p.addLine(to: pt(123, 204))
        p.addLine(to: pt(157, 204))
        p.addLine(to: pt(160, 184))
        p.closeSubpath()
        return p
    }()

    static let collarShadow: Path = {
        var p = Path()
        p.move(to: pt(138, 184))
        p.addLine(to: pt(142, 204))
        p.addLine(to: pt(157, 204))
        p.addLine(to: pt(160, 184))
        p.closeSubpath()
        return p
    }()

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
        p.move(to: pt(137, 202))
        p.addLine(to: pt(122, 196))
        p.addLine(to: pt(123, 214))
        p.addLine(to: pt(137, 208))
        p.closeSubpath()
        return symmetric(p)
    }()

    static let bowTieHighlight: Path = {
        var p = Path()
        p.move(to: pt(136, 203))
        p.addLine(to: pt(124, 198))
        p.addLine(to: pt(125, 204))
        return p
    }()

    static let bowTieKnot = Path(roundedRect: CGRect(x: 135.5, y: 200.5, width: 9, height: 9.5), cornerRadius: 2.0)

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

    static let heardBurst: Path = {
        var p = Path()
        let c = CGPoint(x: 140, y: 112)
        for deg in [-28.0, 0.0, 28.0] {
            let a = deg * .pi / 180
            let inner: CGFloat = 104, outer: CGFloat = 124
            p.move(to: pt(c.x + inner * cos(a), c.y + inner * sin(a)))
            p.addLine(to: pt(c.x + outer * cos(a), c.y + outer * sin(a)))
        }
        return symmetric(p)
    }()

    static let thinkFlicks: Path = {
        var p = Path()
        for (i, deg) in [-62.0, -40.0, -18.0].enumerated() {
            let a = deg * .pi / 180
            let c = pt(184, 84)
            let inner: CGFloat = 40 + CGFloat(i) * 2, outer: CGFloat = 55 + CGFloat(i) * 3
            p.move(to: pt(c.x + inner * cos(a), c.y + inner * sin(a)))
            p.addLine(to: pt(c.x + outer * cos(a), c.y + outer * sin(a)))
        }
        return p
    }()
}
