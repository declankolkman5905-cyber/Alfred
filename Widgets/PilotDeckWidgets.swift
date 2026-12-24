import AppIntents
import SwiftUI
import WidgetKit

private enum AlfredWidgetPalette {
    static let midnight = Color(red: 11 / 255, green: 18 / 255, blue: 34 / 255)
    static let night = Color(red: 28 / 255, green: 42 / 255, blue: 68 / 255)
    static let brass = Color(red: 212 / 255, green: 176 / 255, blue: 106 / 255)
    static let linen = Color(red: 246 / 255, green: 243 / 255, blue: 236 / 255)
}

enum AlfredFeature: String, AppEnum, CaseIterable, Identifiable {
    case pilot, talk, briefing, memory, reports, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .pilot: return "Pilot"
        case .talk: return "Talk"
        case .briefing: return "Briefing"
        case .memory: return "Memory"
        case .reports: return "Reports"
        case .settings: return "Settings"
        }
    }
    var subtitle: String {
        switch self {
        case .pilot: return "Guide my screen"
        case .talk: return "Speak to Alfred"
        case .briefing: return "My day at a glance"
        case .memory: return "What Alfred remembers"
        case .reports: return "Pick up a report"
        case .settings: return "Tune Alfred"
        }
    }
    var symbol: String {
        switch self {
        case .pilot: return "viewfinder"
        case .talk: return "mic.fill"
        case .briefing: return "sunrise.fill"
        case .memory: return "brain.head.profile"
        case .reports: return "doc.text.magnifyingglass"
        case .settings: return "gearshape.fill"
        }
    }
    var url: URL { URL(string: "alfred://\(rawValue)")! }
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Alfred Feature"
    static var caseDisplayRepresentations: [AlfredFeature: DisplayRepresentation] = [
        .pilot: DisplayRepresentation(title: "Pilot", subtitle: "Guide my screen"),
        .talk: DisplayRepresentation(title: "Talk", subtitle: "Speak to Alfred"),
        .briefing: DisplayRepresentation(title: "Briefing", subtitle: "My day at a glance"),
        .memory: DisplayRepresentation(title: "Memory", subtitle: "What Alfred remembers"),
        .reports: DisplayRepresentation(title: "Reports", subtitle: "Pick up a report"),
        .settings: DisplayRepresentation(title: "Settings", subtitle: "Tune Alfred")
    ]
}

struct AlfredFeatureConfigurationIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Choose an Alfred feature"
    static var description = IntentDescription("Pick what the Lock Screen tile opens.")
    @Parameter(title: "Feature", default: .pilot)
    var feature: AlfredFeature
}

struct AlfredFeatureEntry: TimelineEntry {
    let date: Date
    let feature: AlfredFeature
}

struct AlfredFeatureProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> AlfredFeatureEntry { AlfredFeatureEntry(date: Date(), feature: .pilot) }
    func snapshot(for configuration: AlfredFeatureConfigurationIntent, in context: Context) async -> AlfredFeatureEntry {
        AlfredFeatureEntry(date: Date(), feature: configuration.feature)
    }
    func timeline(for configuration: AlfredFeatureConfigurationIntent, in context: Context) async -> Timeline<AlfredFeatureEntry> {
        Timeline(entries: [AlfredFeatureEntry(date: Date(), feature: configuration.feature)], policy: .never)
    }
}

struct AlfredFeatureWidgetView: View {
    let entry: AlfredFeatureEntry
    @Environment(\.widgetFamily) private var family
    private var feature: AlfredFeature { entry.feature }

    var body: some View {
        content
            .widgetURL(feature.url)
            .containerBackground(for: .widget) {
                if family == .systemSmall {
                    LinearGradient(colors: [AlfredWidgetPalette.midnight, AlfredWidgetPalette.night], startPoint: .topLeading, endPoint: .bottomTrailing)
                } else {
                    AccessoryWidgetBackground()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Alfred \(feature.title)")
            .accessibilityHint(feature.subtitle)
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular:
            Image(systemName: feature.symbol).font(.system(size: 17, weight: .semibold))
        case .accessoryRectangular:
            HStack(spacing: 8) {
                Image(systemName: feature.symbol).font(.headline).foregroundStyle(AlfredWidgetPalette.brass)
                VStack(alignment: .leading, spacing: 1) {
                    Text(feature.title).font(.headline).lineLimit(1)
                    Text(feature.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        default:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: feature.symbol).font(.title2.weight(.semibold)).foregroundStyle(AlfredWidgetPalette.brass)
                    Spacer()
                    Circle().fill(AlfredWidgetPalette.brass.opacity(0.85)).frame(width: 7, height: 7)
                }
                Spacer(minLength: 0)
                Text(feature.title).font(.headline).foregroundStyle(AlfredWidgetPalette.linen).lineLimit(1)
                Text(feature.subtitle).font(.caption2).foregroundStyle(AlfredWidgetPalette.linen.opacity(0.72)).lineLimit(2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(4)
        }
    }
}

struct AlfredFeatureWidget: Widget {
    let kind = "AlfredFeatureWidget"
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: AlfredFeatureConfigurationIntent.self, provider: AlfredFeatureProvider()) { entry in
            AlfredFeatureWidgetView(entry: entry)
        }
        .configurationDisplayName("Alfred Feature")
        .description("Open Pilot, Talk, Briefing or another part of Alfred from the Lock Screen.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .systemSmall])
    }
}

#if !targetEnvironment(macCatalyst)
@available(iOS 18.0, *)
struct PilotControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "PilotControl") {
            ControlWidgetButton(action: AlfredPilotControlIntent()) {
                Label("Pilot", systemImage: "viewfinder")
            }
        }
        .displayName("Pilot")
        .description("Opens Alfred's screen pilot.")
    }
}

@available(iOS 18.0, *)
struct BriefingControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "BriefingControl") {
            ControlWidgetButton(action: AlfredBriefingControlIntent()) {
                Label("Briefing", systemImage: "sunrise.fill")
            }
        }
        .displayName("Alfred Briefing")
        .description("Asks Alfred about your day.")
    }
}
#endif
