import SwiftUI
import WidgetKit

struct AlfredEntry: TimelineEntry {
    let date: Date
}

/// One static entry: the widget never changes, it only opens Alfred listening.
struct AlfredProvider: TimelineProvider {
    func placeholder(in context: Context) -> AlfredEntry { AlfredEntry(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (AlfredEntry) -> Void) {
        completion(AlfredEntry(date: Date()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<AlfredEntry>) -> Void) {
        completion(Timeline(entries: [AlfredEntry(date: Date())], policy: .never))
    }
}

/// A small drawn bow tie: two wings and a knot.
struct BowTie: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width, h = rect.height
        let knot = w * 0.16
        let mid = rect.midY
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + h * 0.1))
        p.addLine(to: CGPoint(x: rect.midX - knot / 2, y: mid - h * 0.08))
        p.addLine(to: CGPoint(x: rect.midX - knot / 2, y: mid + h * 0.08))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - h * 0.1))
        p.closeSubpath()
        p.move(to: CGPoint(x: rect.maxX, y: rect.minY + h * 0.1))
        p.addLine(to: CGPoint(x: rect.midX + knot / 2, y: mid - h * 0.08))
        p.addLine(to: CGPoint(x: rect.midX + knot / 2, y: mid + h * 0.08))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - h * 0.1))
        p.closeSubpath()
        p.addRoundedRect(in: CGRect(x: rect.midX - knot / 2, y: mid - h * 0.16, width: knot, height: h * 0.32),
                         cornerSize: CGSize(width: 2, height: 2))
        return p
    }
}

struct AskAlfredView: View {
    @Environment(\.widgetFamily) private var family
    private static let url = URL(string: "alfred://listen")

    var body: some View {
        content
            .widgetURL(Self.url)
            .containerBackground(for: .widget) {
                if family == .systemSmall { Color.black } else { Color.clear }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Ask Alfred")
            .accessibilityHint("Opens Alfred, listening")
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                BowTie().fill(.primary).frame(width: 30, height: 18)
            }
        case .accessoryRectangular:
            HStack(spacing: 8) {
                BowTie().fill(.primary).frame(width: 26, height: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ask Alfred").font(.headline)
                    Text("Tap, master").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        default:
            VStack(spacing: 10) {
                BowTie().fill(.white).frame(width: 52, height: 32)
                Text("Ask Alfred").font(.headline).foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct AskAlfredWidget: Widget {
    let kind = "AskAlfredWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: AlfredProvider()) { _ in
            AskAlfredView()
        }
        .configurationDisplayName("Ask Alfred")
        .description("Tap to talk to Alfred.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
    }
}
