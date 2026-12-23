import Foundation
import UIKit
#if !targetEnvironment(macCatalyst)
import ActivityKit
#endif

/// The small window with the butler that stays over other apps while Alfred guides you.
/// Its layout follows Stardive by Daniel Ou (Apache 2.0); see docs/STARDIVE_COMPARISON.md.
/// The hand only shows where to tap: the owner does the tapping.
enum FloatingButler {
    /// True on iPhone: Alfred is an iPhone app, and the floating butler is made for iPhone.
    static var isSupported: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
    }
}

#if !targetEnvironment(macCatalyst)
// The start / update / stop part is adapted from Stardive's App/IslandController.swift
// (https://github.com/DanielOu1208/stardive, Apache License 2.0, Copyright 2026 Daniel Ou).
extension FloatingButler {
    typealias State = FloatingButlerActivityAttributes.ContentState

    /// Shows the small window on the Dynamic Island and Lock Screen. Returns true if it is on screen.
    /// False when the floating butler is not supported or Live Activities are off.
    @MainActor
    @discardableResult
    static func start(_ state: State) -> Bool {
        guard isSupported, ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        do {
            _ = try Activity.request(attributes: FloatingButlerActivityAttributes(startedAt: .now),
                                     content: ActivityContent(state: state, staleDate: nil),
                                     pushType: nil)
            return true
        } catch {
            return false
        }
    }

    /// Changes what the window shows. Does nothing when there is no window.
    @MainActor
    static func update(_ state: State) async {
        for activity in Activity<FloatingButlerActivityAttributes>.activities {
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    /// Closes the window.
    @MainActor
    static func stop() async {
        for activity in Activity<FloatingButlerActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
#endif
