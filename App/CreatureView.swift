import SwiftUI

/// Alfred, the butler: the owner's artwork, one picture per mode, on a plinth in front of the night city.
/// While he speaks the view moves in to his face, and his mouth follows the voice.
struct CreatureView: View {
    var phase: Assistant.Phase
    var level: Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// When the mode last changed, so the next picture blends from there.
    @State private var motion: CreatureMotion?

    var body: some View {
        TimelineView(.animation(minimumInterval: phase == .sleeping ? 1.0 / 20 : 1.0 / 40, paused: reduceMotion && phase != .speaking)) { ctx in
            CreatureDrawing(phase: phase, level: level, time: ctx.date.timeIntervalSinceReferenceDate,
                            motion: motion, still: reduceMotion)
        }
        .aspectRatio(ButlerCard.ratio, contentMode: .fit)
        .frame(maxWidth: ButlerCard.maxHeight * ButlerCard.ratio, maxHeight: ButlerCard.maxHeight)
        .onChange(of: phase) { old, _ in
            let now = Date().timeIntervalSinceReferenceDate
            motion = (motion ?? CreatureMotion(settledIn: old)).changing(from: old, at: now)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Alfred, your butler")
        .accessibilityValue(phase.rawValue)
    }
}

/// Where things sit on the card, as fractions of its width and height.
enum ButlerCard {
    static let ratio: CGFloat = 413.0 / 592.0      // the city picture
    static let maxHeight: CGFloat = 340
    static let feet = CGPoint(x: 0.4915, y: 0.918) // on top of the plinth
    static let figureHeight: CGFloat = 0.835
    static let figureRatio: CGFloat = 300.0 / 632.0
    static let feetInFigure: CGFloat = 0.6         // the shoes' centre across the figure picture
    static let faceRatio: CGFloat = 196.0 / 272.0
    /// The middle of his head, full length and close up, and how much bigger it is close up.
    /// The view travels between the two, so his head is in the same place when one picture replaces the other.
    static let head = UnitPoint(x: 0.501, y: 0.161)
    /// In two poses he leans, so the view moves in on where his head really is.
    static func head(in pose: String) -> UnitPoint {
        switch pose {
        case "listening": return UnitPoint(x: 0.446, y: 0.167)
        case "yes": return UnitPoint(x: 0.418, y: 0.200)
        default: return head
        }
    }
    static let headCloseUp = UnitPoint(x: 0.4875, y: 0.392)
    static let closeUp: Double = 5.6
    /// How far in the close-up replaces the full figure, in one step: never both, never neither.
    /// Any earlier and the cut edges of the close-up picture would show: the lower one below 0.95, the sides below 0.98.
    static let handOver = 0.98
}

/// When and from what the mode last changed.
struct CreatureMotion {
    static let blend = 0.35 // seconds
    var from: Assistant.Phase
    var changedAt: Double
    /// How far the view had moved in on his face at the change, so an interruption never jumps.
    var zoomAtChange: Double
    /// Where the view was heading for his head, if the change came while it was moving. Nil if it stood still.
    var headAtChange: UnitPoint?

    /// A butler who has been in `phase` for a long time.
    init(settledIn phase: Assistant.Phase) {
        from = phase; changedAt = 0; zoomAtChange = Self.target(phase)
    }

    private static func target(_ phase: Assistant.Phase) -> Double { phase == .speaking ? 1 : 0 }

    /// 0 at the change, easing to 1 after `blend` seconds.
    func progress(at time: Double) -> Double {
        let t = min(1, max(0, (time - changedAt) / Self.blend))
        return t * t * (3 - 2 * t)
    }

    /// 0 shows him full length, 1 shows his face.
    func zoom(in phase: Assistant.Phase, at time: Double) -> Double {
        zoomAtChange + (Self.target(phase) - zoomAtChange) * progress(at: time)
    }

    /// While the view moves in or out, he keeps one pose.
    func pose(in phase: Assistant.Phase) -> String { CreatureDrawing.pose(phase == .speaking ? from : phase) }

    /// The pose that fades out. None once the view moves: two enlarged drawings would stand side by side.
    var fadingPose: String? { from == .speaking || headAtChange != nil ? nil : CreatureDrawing.pose(from) }

    /// The place of his head at full length. After an interrupted move it glides to the new pose's place.
    func head(in phase: Assistant.Phase, at time: Double) -> UnitPoint {
        let end = ButlerCard.head(in: pose(in: phase)), p = progress(at: time)
        guard let start = headAtChange else { return end }
        return UnitPoint(x: start.x + (end.x - start.x) * p, y: start.y + (end.y - start.y) * p)
    }

    func changing(from old: Assistant.Phase, at time: Double) -> CreatureMotion {
        var m = CreatureMotion(settledIn: old)
        m.zoomAtChange = zoom(in: old, at: time)
        if m.zoomAtChange > 0, m.zoomAtChange < 1 { m.headAtChange = head(in: old, at: time) }
        m.changedAt = time
        return m
    }
}

/// One frame of the butler at a given time, in seconds. Same inputs, same picture.
/// `still` shows the settled picture for the mode, for Reduce Motion; his mouth still follows the voice.
struct CreatureDrawing: View {
    var phase: Assistant.Phase
    var level: Float
    var time: Double
    var motion: CreatureMotion? = nil
    var still = false

    var body: some View {
        let m = still ? CreatureMotion(settledIn: phase) : motion ?? CreatureMotion(settledIn: phase)
        let change = m.progress(at: time)
        let zoom = m.zoom(in: phase, at: time)
        let loud = Double(min(max(level, 0), 1))
        let dim = Self.dimming(m.from) + (Self.dimming(phase) - Self.dimming(m.from)) * change
        // His lips move only while he speaks. The level is the microphone's, which may hear nothing of him.
        let lips = phase != .speaking ? 0 : loud >= Self.quiet ? loud : still ? 0.2 : Self.chatter(at: time)
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let size = pow(ButlerCard.closeUp, zoom)
            let along = (size - 1) / (ButlerCard.closeUp - 1)
            let pose = m.pose(in: phase), drawn = ButlerCard.head(in: pose), head = m.head(in: phase, at: time)
            let dx = (ButlerCard.headCloseUp.x - head.x) * w, dy = (ButlerCard.headCloseUp.y - head.y) * h
            ZStack {
                ButlerArt.image("city").resizable()
                    .frame(width: w, height: h)
                    .scaleEffect(1 + 0.3 * along, anchor: .bottom) // the whole moon leaves over the top edge
                Color.black.opacity(dim) // the city sleeps, he stays clear
                if phase == .listening {
                    // A soft light behind his head that grows with the owner's voice.
                    RadialGradient(colors: [Color(red: 1, green: 0.93, blue: 0.72).opacity(0.16 + 0.5 * loud), .clear],
                                   center: ButlerCard.head, startRadius: 0, endRadius: w * (0.34 + 0.16 * loud))
                        .blendMode(.screen).opacity(change)
                }
                if zoom < ButlerCard.handOver {
                    figure(now: pose, before: m.fadingPose ?? pose, change: change, w: w, h: h)
                        .scaleEffect(size, anchor: drawn)
                        .offset(x: (head.x - drawn.x) * w + dx * along, y: (head.y - drawn.y) * h + dy * along)
                } else {
                    face(open: lips, w: w, h: h)
                        .scaleEffect(size / ButlerCard.closeUp, anchor: ButlerCard.headCloseUp)
                        .offset(x: dx * (along - 1), y: dy * (along - 1))
                }
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: w * 0.06, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: w * 0.06, style: .continuous).strokeBorder(Color.black.opacity(0.7), lineWidth: 1.5))
        }
    }

    /// Below this level his mouth is drawn shut, so the talking rhythm takes over.
    private static let quiet = 0.08

    /// A talking rhythm from the time alone: about four uneven openings a second. A 0 in the list is a short rest.
    private static func chatter(at time: Double) -> Double {
        let peaks = [0.45, 0.9, 0.2, 0.45, 0, 0.9, 0.45, 0.2, 0.9, 0.45, 0, 0.2, 0.45, 0.9, 0.2, 0.45, 0, 0.9, 0.2]
        let beat = time * 4.6 + 0.35 * sin(time * 2.3) // the sine makes some syllables longer than others
        let part = beat - beat.rounded(.down)
        if part < 0.12 || part > 0.88 { return 0 }
        let peak = peaks[Int(beat) % peaks.count]
        return part < 0.3 || part > 0.7 ? min(peak, 0.2) : peak
    }

    private static func dimming(_ phase: Assistant.Phase) -> Double { phase == .sleeping ? 0.32 : 0 }

    static func pose(_ phase: Assistant.Phase) -> String {
        switch phase {
        case .sleeping, .speaking: return "standby"
        case .listening: return "listening"
        case .heard: return "yes"
        case .reading, .thinking: return "thinking"
        case .preparing, .approving, .executing: return "tray"
        }
    }

    /// Full length. He breathes and sways a little; a new pose fades in over the old one.
    private func figure(now: String, before: String, change: Double, w: CGFloat, h: CGFloat) -> some View {
        let fh = h * ButlerCard.figureHeight, fw = fh * ButlerCard.figureRatio
        let t = still ? 0 : time
        return ZStack {
            Ellipse().fill(Color.black.opacity(0.4)).frame(width: w * 0.27, height: h * 0.018)
                .position(x: w * ButlerCard.feet.x, y: h * (ButlerCard.feet.y - 0.004))
            ZStack {
                if now != before && change < 1 {
                    ButlerArt.image(before).resizable().opacity(1 - max(0, (change - 0.3) / 0.7))
                }
                ButlerArt.image(now).resizable().opacity(now == before ? 1 : min(1, change / 0.7))
            }
            .frame(width: fw, height: fh)
            .scaleEffect(x: 1, y: 1 + 0.004 * sin(t * 1.7), anchor: .bottom)
            .rotationEffect(.degrees(0.35 * sin(t * 0.8)), anchor: UnitPoint(x: ButlerCard.feetInFigure, y: 1))
            .position(x: w * ButlerCard.feet.x + fw * (0.5 - ButlerCard.feetInFigure), y: h * ButlerCard.feet.y - fh * 0.494)
        }
    }

    /// His face, close up: the mouth opens as far as `open` says, and he blinks between words.
    private func face(open: Double, w: CGFloat, h: CGFloat) -> some View {
        let fw = w * 1.04, fh = fw / ButlerCard.faceRatio
        let t = still ? 0 : time
        let blinking = !still && t.truncatingRemainder(dividingBy: 4.3) < 0.15
        let mouth = open < Self.quiet ? (blinking ? "blink" : "talk-closed") : open < 0.3 ? "talk-small" : open < 0.6 ? "talk-medium" : "talk-wide"
        return ButlerArt.image(mouth).resizable()
            .frame(width: fw, height: fh)
            .rotationEffect(.degrees(0.9 * sin(t * 2.1)), anchor: .bottom)
            .position(x: w * 0.5, y: h * 0.09 + fh * 0.5 + (still ? 0 : h * 0.008 * CGFloat(sin(t * 3.1))))
    }
}
