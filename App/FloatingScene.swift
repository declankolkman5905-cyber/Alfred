import CoreGraphics
import Foundation

/// What the small floating window over other apps shows right now. FloatingPicture draws it, FloatingButler puts it on the screen.
/// iOS lets no app tap in another one: his hand shows the spot, the owner taps.
struct FloatingScene: Equatable {
    /// The owner's pictures, by the end of their file name (butler-….png).
    enum Pose: String { case standby, listening, thinking, tray, yes, talking }

    /// Where he points: a copy of the shared screen and the spot on it, both from 0 to 1 from the top left.
    struct Target: Equatable {
        var id: Int
        var picture: CGImage
        var spot: CGPoint
        static func == (a: Target, b: Target) -> Bool { a.id == b.id }
    }

    var pose: Pose = .standby
    /// The voice, 0 to 1. Moves his mouth and the light behind him.
    var level: Double = 0
    /// What he says to do, short.
    var caption: String?
    var target: Target?

    /// Nothing of the owner's shows on a locked iPhone, and no copy of the screen once sharing has ended.
    func safe(locked: Bool, sharing: Bool) -> FloatingScene {
        var s = self
        if locked || !sharing { s.target = nil }
        if locked { s.caption = nil }
        return s
    }
}
