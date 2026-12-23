import Foundation

/// What the butler is doing, as anyone may read it on a locked iPhone. Shared by the app and the AlfredWidgets
/// extension. Only these fixed kinds cross over: never the question, the answer or the goal.
enum ButlerDoing: String, Codable, Hashable, CaseIterable {
    case ready, listening, thinking, speaking, guiding, needsYou

    var words: StaticString {
        switch self {
        case .ready: return "At your service"
        case .listening: return "Listening"
        case .thinking: return "One moment"
        case .speaking: return "Speaking"
        case .guiding: return "Guiding you"
        case .needsYou: return "I need your approval. Open me, master."
        }
    }

    var symbol: StaticString {
        switch self {
        case .ready: return "bell"
        case .listening: return "mic"
        case .thinking: return "ellipsis"
        case .speaking: return "waveform"
        case .guiding: return "hand.point.up.left"
        case .needsYou: return "exclamationmark.circle"
        }
    }

    /// A stale activity may be left by a closed app, so it claims nothing.
    func shown(stale: Bool) -> ButlerDoing { stale ? .ready : self }
}

#if !targetEnvironment(macCatalyst)
import ActivityKit

struct ButlerActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var doing: ButlerDoing
    }
    /// The system ends an activity after 8 hours; the app replaces an old one before that.
    var startedAt: Date
}
#endif
