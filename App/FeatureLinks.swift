import SwiftUI

/// The features reachable from a Lock Screen widget or control. `alfred://listen` stays owned by RootView.
enum AlfredLink: String, CaseIterable, Identifiable {
    case talk, pilot, briefing, memory, reports, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .talk: return "Talk to Alfred"
        case .pilot: return "Pilot"
        case .briefing: return "Briefing"
        case .memory: return "Memory"
        case .reports: return "Reports"
        case .settings: return "Settings"
        }
    }

    var url: URL { URL(string: "alfred://\(rawValue)")! }

    static func parse(_ url: URL) -> AlfredLink? {
        guard url.scheme?.lowercased() == "alfred", url.query == nil else { return nil }
        let host = url.host?.lowercased() ?? ""
        if host == "listen" { return nil }   // existing RootView handler owns the Ask Alfred widget link
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        if host == "open" || host == "feature" { return AlfredLink(rawValue: path) }
        guard path.isEmpty else { return nil }
        return AlfredLink(rawValue: host)
    }
}

@MainActor
final class FeatureRouter: ObservableObject {
    static let shared = FeatureRouter()
    @Published var sheet: AlfredLink?

    private init() {}

    func open(_ url: URL) {
        guard let link = AlfredLink.parse(url) else { return }
        open(link)
    }

    func open(_ link: AlfredLink) {
        switch link {
        case .talk:
            // The same as the Talk button and the Talk control: listen at once, with no greeting in the way.
            Assistant.shared.listenNow(greet: false)
        case .pilot:
            Assistant.shared.openPilotFromLockScreen()
        case .briefing:
            Assistant.shared.deliverLockScreenBriefing()
        case .memory, .reports, .settings:
            // The pages show private data, so they wait until the iPhone is unlocked.
            guard !DeviceLock.isLocked else { Assistant.shared.tell(DeviceLock.line); return }
            // Like the camera and photo sheets: no question or consent prompt is shown over this sheet.
            Assistant.shared.otherSheetOpen = true
            sheet = link
        }
    }
}

/// Waits for the app to be active before acting: a widget can launch Alfred before the scene is ready.
struct FeatureLinkHost: ViewModifier {
    @ObservedObject private var router = FeatureRouter.shared

    func body(content: Content) -> some View {
        content
            .onOpenURL { url in
                Task { @MainActor in
                    _ = await Assistant.shared.waitUntilActive()
                    FeatureRouter.shared.open(url)
                }
            }
            .sheet(item: $router.sheet, onDismiss: { Assistant.shared.otherSheetClosed() }) { link in
                AlfredLinkSheet(link: link)
                    .preferredColorScheme(.dark)
            }
    }
}

private struct AlfredLinkSheet: View {
    let link: AlfredLink
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch link {
                case .memory: MemoryView()
                case .reports: ReportsView()
                case .settings: SettingsView()
                default: EmptyView()
                }
            }
            .navigationTitle(link.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .tint(Theme.accent)
    }
}

extension Assistant {
    /// The Pilot tile and control open the real Pilot sheet, prefilled, or show the run already going.
    /// A control may run while the app is still coming to the front, so it waits for that first.
    func openPilotFromLockScreen() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.waitUntilActive()
            guard !self.pilotOpen else { return }
            if let run = self.roamingPilot {
                self.pilotRequest = PilotRequest(goal: run.goal, adopted: run)
                return
            }
            guard !self.pilotActive else { return }
            let sharing = SharedScreen.state.isRunning
            self.pilotRequest = .init(goal: "Guide me on this screen.", sharesFirst: !sharing)
        }
    }

    /// Uses the real morning-briefing path: it checks the lock, marks the briefing as given, uses the owner's
    /// news topics, and speaks through the same run as the Briefing button. From a Lock Screen control iOS opens
    /// the app (asking for Face ID or the passcode) first, so this waits until the app is really in front.
    func deliverLockScreenBriefing() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.waitUntilActive()
            self.runBriefing()
        }
    }
}
