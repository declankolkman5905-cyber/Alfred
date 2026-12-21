import Foundation

/// The timing decisions of the broadcast extension, with no ReplayKit or UIKit in sight so they can be
/// tested on their own. One frame is written per `interval`. A frame that arrives inside the window is
/// held (at most one, the latest, because the extension has a ~50 MB limit) and written when the window
/// ends, so the saved image is the final screen of an animation, not a mid-transition one. While the
/// screen is still, `tick` asks for the latest received frame to be written again once per `interval`.
struct FrameGate<Frame> {
    enum Tick {
        case none
        /// The window ended with a frame waiting: write it.
        case write(Frame)
        /// Nothing new arrived: write the latest received frame (already written) again.
        case rewriteLatest
    }

    let interval: TimeInterval
    private var lastWrite: Date?
    private var pending: Frame?
    private var running = true

    init(interval: TimeInterval = 1) { self.interval = interval }

    var hasPending: Bool { pending != nil }

    /// A frame arrived. Returns it if it should be written now; otherwise it is held, replacing any
    /// earlier held frame.
    mutating func receive(_ frame: Frame, at now: Date) -> Frame? {
        guard running else { return nil }
        if let last = lastWrite, now.timeIntervalSince(last) < interval {
            pending = frame
            return nil
        }
        pending = nil
        lastWrite = now
        return frame
    }

    /// Called often (a few times a second). Says what to write now, if anything.
    mutating func tick(at now: Date) -> Tick {
        guard running, let last = lastWrite, now.timeIntervalSince(last) >= interval else { return .none }
        lastWrite = now
        if let frame = pending {
            pending = nil
            return .write(frame)
        }
        return .rewriteLatest
    }

    /// Pause or finish: nothing is written until `resume`, and any held frame is dropped.
    mutating func halt() {
        running = false
        pending = nil
        lastWrite = nil
    }

    mutating func resume() { running = true }
}
