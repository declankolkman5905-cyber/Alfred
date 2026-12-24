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
            Assistant.shared.listenNow()
        case .pilot:
            Assistant.shared.openPilotFromLockScreen()
        case .briefing:
            Assistant.shared.deliverLockScreenBriefing()
        case .memory, .reports, .settings:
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
    /// The Pilot tile opens the real Pilot sheet, prefilled, and lets iOS's own share sheet start when needed.
    func openPilotFromLockScreen() {
        let sharing = SharedScreen.state.isRunning
        pilotRequest = .init(goal: "Guide me on this screen.", sharesFirst: !sharing)
    }

    /// Uses the app's real morning-briefing path: it checks the lock, marks the briefing as given,
    /// uses the owner's news topics, and speaks through the same run as the Briefing button.
    func deliverLockScreenBriefing() {
        runBriefing()
    }
}
