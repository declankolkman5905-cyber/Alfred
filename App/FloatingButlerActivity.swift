import Foundation
#if !targetEnvironment(macCatalyst)
import ActivityKit
import AppIntents

// Adapted from Stardive by Daniel Ou (https://github.com/DanielOu1208/stardive), Apache License 2.0:
//   Shared/StardiveActivityAttributes.swift and Shared/StopSessionIntent.swift
// Changes for Alfred: the names, a "guiding" phase, a "hint" line in place of the "heard" line,
// and a Stop button that only closes the floating butler window.
// See docs/STARDIVE_COMPARISON.md and THIRD_PARTY_NOTICES.md.

extension Notification.Name {
    /// Posted by the Stop button in the Dynamic Island and on the Lock Screen.
    static let floatingButlerStopRequested = Notification.Name("alfred.floatingButler.stopRequested")
}

/// What the Dynamic Island and Lock Screen show while the floating butler is up.
/// Shared by the app and the AlfredWidgets extension (compiled into both targets).
struct FloatingButlerActivityAttributes: ActivityAttributes {
    enum Phase: String, Codable, Hashable {
        case idle, listening, thinking, guiding, done, error

        var symbol: String {
            switch self {
            case .idle: "person.crop.circle"
            case .listening: "waveform"
            case .thinking: "ellipsis"
            case .guiding: "hand.tap.fill"
            case .done: "checkmark.circle.fill"
            case .error: "xmark.octagon.fill"
            }
        }
    }

    struct ContentState: Codable, Hashable {
        var phase: Phase
        /// One or two words for the compact island, such as "Guiding".
        var label: String
        /// The line under the label: where to tap, or what Alfred is doing.
        var hint: String
    }

    var startedAt: Date
}

/// The Stop button in the Dynamic Island. A LiveActivityIntent runs in the app's process, so
/// posting this note reaches the floating butler without bringing Alfred to the front.
struct StopFloatingButlerIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop Alfred's floating butler"
    static var isDiscoverable: Bool = false

    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .floatingButlerStopRequested, object: nil)
        return .result()
    }
}
#endif
