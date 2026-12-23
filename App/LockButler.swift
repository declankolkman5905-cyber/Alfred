import Combine
import Foundation
#if !targetEnvironment(macCatalyst)
import ActivityKit
import UIKit
#endif

/// The butler on the Lock Screen and in the Dynamic Island, as a Live Activity.
@MainActor
final class LockButler {
    static let shared = LockButler()

    /// The owner lets Alfred be seen outside his app.
    var wanted: () -> Bool = { Settings.shared.floatButler }
    var doing: () -> ButlerDoing = {
        let a = Assistant.shared
        return LockButler.kind(a.phase, pilot: a.pilotActive, asking: a.consentPrompt != nil || a.pilot?.confirmation != nil || a.pilot?.needsOwner == true)
    }

    // MARK: decisions
    enum Move: Equatable { case start, replace, end, keep }
    static let oldest: TimeInterval = 6 * 3600
    static let gap: TimeInterval = 0.5
    static let staleAfter: TimeInterval = 10 * 60

    /// `startedAt` is nil when none is running. `keep` leaves things as they are, running or not.
    static func move(wanted: Bool, startedAt: Date?, now: Date) -> Move {
        guard let startedAt else { return wanted ? .start : .keep }
        if !wanted { return .end }
        return now.timeIntervalSince(startedAt) > oldest ? .replace : .keep
    }

    /// Nil: nothing to send. Otherwise how long to wait before sending.
    static func delay(_ new: ButlerDoing, shown: ButlerDoing?, lastSent: Date?, now: Date) -> TimeInterval? {
        guard new != shown else { return nil }
        guard let lastSent else { return 0 }
        return max(0, gap - now.timeIntervalSince(lastSent))
    }

    /// An approval sheet may be up in the `reading` phase too, hence `asking`.
    static func kind(_ phase: Assistant.Phase, pilot: Bool, asking: Bool) -> ButlerDoing {
        if asking || phase == .approving { return .needsYou }
        if pilot { return .guiding }
        switch phase {
        case .sleeping: return .ready
        case .listening, .heard: return .listening
        case .reading, .thinking, .preparing, .executing: return .thinking
        case .approving: return .needsYou
        case .speaking: return .speaking
        }
    }

    /// Stops a pilot run, speech and the current question, and nothing else: what waits for the owner stays.
    static func stop(_ a: Assistant) {
        a.pilot?.stop()
        if a.pilotActive {
            a.voice.stopSpeaking()
        } else if !a.line.isIdle || a.voice.mode == .speaking || a.voice.mode == .command || a.consentPrompt != nil || a.phase.tapStops {
            a.cancelCurrent(keepWaiting: true)
        }
    }

#if targetEnvironment(macCatalyst)
    // The Catalyst type-check SDK gates ActivityKit behind a far newer version than iOS 16.2, so it gets a no-op.
    private init() { ButlerStop.action = { LockButler.stop(.shared) } }
    func appBecameActive() {}
    func refresh() {}
    func end() {}
#else
    private var activity: Activity<ButlerActivityAttributes>?
    private var shown: ButlerDoing?
    private var lastSent: Date?
    private var pending: Task<Void, Never>?
    private var clearedLeftovers = false
    private var switched: AnyCancellable?

    private init() {
        ButlerStop.action = { LockButler.stop(.shared) }
        // The switch takes effect at once; it is only ever flipped with the app in front.
        switched = Settings.shared.$floatButler.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated {
                if UIApplication.shared.applicationState == .active { self?.appBecameActive() }
            }
        }
    }

    /// Activity.request only works in the foreground.
    func appBecameActive() {
        if !clearedLeftovers {
            clearedLeftovers = true
            end()
        }
        let live = activity.flatMap { $0.activityState == .active || $0.activityState == .stale ? $0 : nil }
        switch Self.move(wanted: wanted(), startedAt: live?.attributes.startedAt, now: Date()) {
        case .start, .replace: start()
        case .end: end()
        case .keep:
            shown = nil   // send again, which also puts off the stale date
            refresh()
        }
    }

    /// The last state wins: a delayed update asks `doing` when its time comes.
    func refresh() {
        guard let activity else { return }
        guard wanted() else { end(); return }
        guard pending == nil else { return }
        let new = doing()
        guard let delay = Self.delay(new, shown: shown, lastSent: lastSent, now: Date()) else { return }
        if delay > 0 {
            pending = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.pending = nil
                self?.refresh()
            }
            return
        }
        shown = new
        lastSent = Date()
        let content = content(new)
        Task { await activity.update(content) }
    }

    /// Ends every butler activity, those of an earlier launch too.
    func end() {
        pending?.cancel()
        pending = nil
        activity = nil
        shown = nil
        finish(Activity<ButlerActivityAttributes>.activities)
    }

    private func start() {
        // With Live Activities switched off nothing is asked and nothing happens.
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let old = Activity<ButlerActivityAttributes>.activities
        let kind = doing()
        guard let new = try? Activity.request(attributes: ButlerActivityAttributes(startedAt: Date()),
                                              content: content(kind), pushType: nil) else { return }
        pending?.cancel()
        pending = nil
        activity = new
        shown = kind
        lastSent = Date()
        finish(old)
    }

    private func content(_ kind: ButlerDoing) -> ActivityContent<ButlerActivityAttributes.ContentState> {
        ActivityContent(state: .init(doing: kind), staleDate: Date().addingTimeInterval(Self.staleAfter))
    }

    private func finish(_ activities: [Activity<ButlerActivityAttributes>]) {
        for activity in activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }
#endif
}
