import Foundation

/// Tells from the loudness alone whether someone may be talking. In doubt it says yes: a needless start costs a
/// little battery, a missed name costs the whole request.
struct SpeechGate {
    private(set) var open = false
    /// How loud the room is when nobody talks. It follows a hum slowly, and never so far that a voice is lost in it.
    private var room: Float = 0.001
    private var quiet = 0.0
    static let hold = 3.0

    mutating func hears(_ rms: Float, for seconds: Double) -> Bool {
        room = rms < room ? room * 0.7 + rms * 0.3 : min(0.01, room + (rms - room) * Float(min(1, seconds / 30)))
        if rms > max(0.0015, room * 2) {
            (open, quiet) = (true, 0)
        } else {
            quiet += seconds
            if quiet >= Self.hold { open = false }
        }
        return open
    }
}
