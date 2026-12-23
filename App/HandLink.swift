import CryptoKit
import Foundation
import SwiftUI
import UltronKit

/// Alfred's side of the tapping helper: whether he may tap at all, and the one question that makes him tap.
/// The kernel has judged the step before; this can only refuse more, never allow more.
@MainActor
final class HandLink: ObservableObject {
    static let shared = HandLink()

    enum Outcome: Equatable {
        case tapped
        /// He has pointed; the owner taps. `line` is said, nil when there is nothing to explain.
        case yours(line: String?)
    }

    /// The helper answered the last time it was asked.
    @Published private(set) var answers = false

    var send: (HandSignal.Ask, SymmetricKey) async throws -> HandSignal.Answer = { try await HandCall.send($0, key: $1) }

    /// The Mac starts Alfred once with the key in his environment. It is kept in the Keychain, on this iPhone only.
    static func takeKey(_ environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let hex = environment[HandSignal.environmentKey], HandSignal.key(hex) != nil else { return }
        Keychain.set("handKey", hex, accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
        unsetenv(HandSignal.environmentKey)
    }

    /// nil when he may try. Words only where the owner would wonder.
    static func obstacle(on: Bool, apps: [String], hasKey: Bool, locked: Bool, sharing: Bool, inFront: Bool, english: Bool) -> Outcome? {
        guard on, !apps.isEmpty, hasKey, sharing, !locked, !inFront, english else { return .yours(line: nil) }
        return nil
    }

    /// `asked`: this step needed the owner's approval, so the tap itself is the owner's too.
    func tap(_ spot: CGPoint, says: String, asked: Bool, isStopped: () -> Bool) async -> Outcome {
        let s = Settings.shared
        let hex = Keychain.get("handKey")
        guard !asked, PilotRules.sensitiveRefusal(says) == nil,
              Self.obstacle(on: s.handTaps, apps: s.handApps, hasKey: !hex.isEmpty, locked: DeviceLock.isLocked, sharing: SharedScreen.isLive,
                            inFront: UIApplication.shared.applicationState == .active,
                            english: Locale.preferredLanguages.first?.hasPrefix("en") == true) == nil,
              let key = HandSignal.key(hex) else { return .yours(line: nil) }
        guard !HandRules.isDangerous(says) else { return .yours(line: HandRules.Refusal.danger.line) }
        // The owner sees his hand on the spot first, and can still say stop.
        try? await Task.sleep(nanoseconds: 700_000_000)
        guard !isStopped(), !DeviceLock.isLocked else { return .yours(line: nil) }
        let ask = HandSignal.Ask(kind: .tap, apps: s.handApps, x: spot.x, y: spot.y, says: String(says.prefix(300)))
        do {
            let answer = try await send(ask, key)
            answers = true
            return answer.tapped ? .tapped : .yours(line: (answer.refusal ?? .failed).line)
        } catch {
            answers = false
            // He may have tapped although the answer got lost, so he does not try again.
            return .yours(line: nil)
        }
    }

    /// For the settings and the self-check.
    func check() async {
        guard let key = HandSignal.key(Keychain.get("handKey")) else { answers = false; return }
        answers = (try? await send(HandSignal.Ask(kind: .hello), key)) != nil
    }
}

/// Settings: may he tap, and where.
struct HandSettingsSection: View {
    @ObservedObject private var s = Settings.shared
    @ObservedObject private var hand = HandLink.shared

    var body: some View {
        Section {
            Toggle("Let Alfred tap for me", isOn: $s.handTaps)
            if s.handTaps {
                Label(hand.answers ? "The tapping helper is running." : "The tapping helper isn't running. Start it from your Mac.",
                      systemImage: hand.answers ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.footnote)
                ForEach(HandApp.all) { app in
                    Toggle(app.name, isOn: Binding(
                        get: { s.handApps.contains(app.id) },
                        set: { on in s.handApps = s.handApps.filter { $0 != app.id } + (on ? [app.id] : []) }))
                }
            }
        } header: {
            Text("Alfred's hand")
        } footer: {
            Text("While you share your screen and I guide you, I tap for you in the apps you choose here. I never type, and I leave sending, paying, deleting and anything unclear to you. I never tap while your iPhone is locked. A small helper app does the tapping; it has to be started from your Mac, again after each restart of your iPhone.")
        }
        .task(id: s.handTaps) { if s.handTaps { await hand.check() } }
    }
}
