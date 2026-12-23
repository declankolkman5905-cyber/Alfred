import Combine
import CoreGraphics
import UIKit

/// Joins FloatingButler to the app: when he floats, what he shows, and what his window's buttons do.
@MainActor
enum FloatingLink {
    /// The screen pilot, for its state and for Stop.
    static weak var pilot: PilotController?
    /// Where he points, with what he says about it.
    private(set) static var target: FloatingScene.Target?
    private(set) static var caption: String?
    private static var lastID = 0
    private static var watching: Set<AnyCancellable> = []

    /// Once, at launch.
    static func start() {
        guard watching.isEmpty else { return }
        let butler = FloatingButler.shared
        butler.wanted = {
            wanted(switchOn: Settings.shared.floatButler,
                   pilotBusy: pilot?.running == true || pilot?.waiting == true,
                   alwaysListen: Settings.shared.alwaysListen, micRunning: Assistant.shared.voice.isRunning)
        }
        butler.scene = {
            scene(phase: Assistant.shared.phase, speaking: Assistant.shared.voice.mode == .speaking, level: Double(Assistant.shared.voice.level),
                  target: target, caption: caption, locked: DeviceLock.isLocked, sharing: SharedScreen.isLive)
        }
        butler.onStop = { if pilot?.running == true || pilot?.waiting == true { pilot?.stop() } }
        // @Published sends before the value is set: look one turn later.
        Settings.shared.$floatButler.map { _ in () }
            .merge(with: Settings.shared.$alwaysListen.map { _ in () },
                   Assistant.shared.$phase.map { _ in () },
                   Assistant.shared.voice.$isRunning.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { MainActor.assumeIsolated { changed() } }
            .store(in: &watching)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { _ in MainActor.assumeIsolated { FloatingButler.shared.close() } }
            .store(in: &watching)
        changed()
    }

    static func changed() { FloatingButler.shared.refresh() }

    /// `spot` is from 0 to 1 from the top left of `picture`.
    static func pointed(picture: CGImage, spot: CGPoint, caption: String) {
        lastID += 1
        target = .init(id: lastID, picture: picture, spot: spot)
        self.caption = caption
        changed()
    }

    static func clearTarget() {
        target = nil
        caption = nil
        changed()
    }

    nonisolated static func wanted(switchOn: Bool, pilotBusy: Bool, alwaysListen: Bool, micRunning: Bool) -> Bool {
        switchOn && (pilotBusy || (alwaysListen && micRunning))
    }

    static func pose(_ phase: Assistant.Phase) -> FloatingScene.Pose {
        switch phase {
        case .speaking: return .talking
        case .listening, .heard: return .listening
        case .thinking, .executing: return .thinking
        case .approving: return .tray
        case .sleeping, .reading, .preparing: return .standby
        }
    }

    /// `speaking`: during a pilot run the phase stays asleep while he talks.
    static func scene(phase: Assistant.Phase, speaking: Bool = false, level: Double, target: FloatingScene.Target?, caption: String?,
                      locked: Bool, sharing: Bool) -> FloatingScene {
        FloatingScene(pose: speaking ? .talking : pose(phase), level: min(max(level, 0), 1), caption: caption, target: target)
            .safe(locked: locked, sharing: sharing)
    }
}
