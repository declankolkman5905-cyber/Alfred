import Foundation
import SwiftUI
import UltronKit

/// Brass-and-midnight HUD for the screen pilot. Every readout comes from the running
/// PilotController: the deck never invents progress, taps or approval state.
struct PilotDeckView: View {
    @ObservedObject var pilot: PilotController
    var displayGoal = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var status: PilotDeckStatus {
        if pilot.confirmation != nil { return .needsYou }
        if pilot.waiting { return .acquiring }
        if pilot.running { return .guiding }
        switch pilot.ending {
        case .failed?: return .failed
        case .stopped?: return .stopped
        case .finished?: return .finished
        case nil: break
        }
        if pilot.outcome != nil { return .finished }
        return .ready
    }

    private var latest: PilotLogEntry? { pilot.entries.last }

    private var goal: String {
        let raw = pilot.goal.isEmpty ? displayGoal : pilot.goal
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Tell Alfred what to do on this screen." : text
    }

    private var risk: PilotRisk? { latest?.risk }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Label("PILOT DECK", systemImage: "viewfinder")
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(1.5)
                    .foregroundStyle(Theme.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 6)
                statusBadge
            }

            HStack(alignment: .center, spacing: 14) {
                PilotReticle(status: status, reduceMotion: reduceMotion)
                    .frame(width: 108, height: 108)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 7) {
                    Text(goal)
                        .font(.headline)
                        .foregroundStyle(Theme.highlight)
                        .lineLimit(3)
                        .minimumScaleFactor(0.8)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(status.detail)
                        .font(.caption)
                        .foregroundStyle(Theme.mutedText)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                    readouts
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(deckBackground)
        .overlay(cornerBrackets)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pilot deck")
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        let riskWord = risk?.rawValue ?? "none yet"
        return "\(status.accessibility). \(goal). Step \(pilot.entries.count) of at most \(PilotRun.stepLimit). Risk \(riskWord)."
    }

    private var statusBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(status.tint)
                .frame(width: 7, height: 7)
            Text(status.title)
                .font(.system(.caption2, design: .monospaced, weight: .bold))
                .tracking(0.9)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(status.tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(status.tint.opacity(0.13)))
        .overlay(Capsule().stroke(status.tint.opacity(0.42), lineWidth: 1))
    }

    private var readouts: some View {
        HStack(spacing: 16) {
            readout(label: "STEPS", value: String(format: "%02d/%02d", pilot.entries.count, PilotRun.stepLimit), tint: Theme.accent)
            readout(label: "RISK", value: risk?.rawValue.uppercased() ?? "—", tint: riskTint)
        }
    }

    private var riskTint: Color {
        switch risk {
        case .low: return Theme.mint
        case .medium: return Theme.buttercream
        case .high: return Theme.warning
        case nil: return Theme.mutedText
        }
    }

    private func readout(label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(.caption2, design: .monospaced, weight: .semibold))
                .tracking(1.1)
                .foregroundStyle(Theme.mutedText)
            Text(value)
                .font(.system(.footnote, design: .monospaced, weight: .bold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
    }

    private var deckBackground: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [Theme.backgroundTop, Theme.backgroundBottom.opacity(0.96)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [Theme.accent.opacity(0.56), Theme.accent.opacity(0.12), Theme.accent.opacity(0.38)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(color: Theme.accent.opacity(0.12), radius: 12, x: 0, y: 4)
    }

    private var cornerBrackets: some View {
        GeometryReader { geo in
            Path { p in
                let inset: CGFloat = 7
                let len: CGFloat = 14
                let maxX = geo.size.width - inset
                let maxY = geo.size.height - inset
                p.move(to: CGPoint(x: inset, y: inset + len))
                p.addLine(to: CGPoint(x: inset, y: inset))
                p.addLine(to: CGPoint(x: inset + len, y: inset))
                p.move(to: CGPoint(x: maxX - len, y: inset))
                p.addLine(to: CGPoint(x: maxX, y: inset))
                p.addLine(to: CGPoint(x: maxX, y: inset + len))
                p.move(to: CGPoint(x: maxX, y: maxY - len))
                p.addLine(to: CGPoint(x: maxX, y: maxY))
                p.addLine(to: CGPoint(x: maxX - len, y: maxY))
                p.move(to: CGPoint(x: inset + len, y: maxY))
                p.addLine(to: CGPoint(x: inset, y: maxY))
                p.addLine(to: CGPoint(x: inset, y: maxY - len))
            }
            .stroke(Theme.accent.opacity(0.72), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .allowsHitTesting(false)
    }
}

private enum PilotDeckStatus {
    case ready, acquiring, guiding, needsYou, finished, stopped, failed

    var title: String {
        switch self {
        case .ready: return "READY"
        case .acquiring: return "ACQUIRING"
        case .guiding: return "GUIDING"
        case .needsYou: return "NEEDS YOU"
        case .finished: return "DONE"
        case .stopped: return "STOPPED"
        case .failed: return "ERROR"
        }
    }

    var symbol: String {
        switch self {
        case .ready: return "viewfinder"
        case .acquiring: return "rectangle.dashed.badge.record"
        case .guiding: return "eye"
        case .needsYou: return "exclamationmark.shield"
        case .finished: return "checkmark.seal"
        case .stopped: return "stop.circle"
        case .failed: return "exclamationmark.triangle"
        }
    }

    var tint: Color {
        switch self {
        case .ready: return Theme.accent
        case .acquiring: return Theme.thinking
        case .guiding: return Theme.mint
        case .needsYou: return Theme.warning
        case .finished: return Theme.mint
        case .stopped: return Theme.buttercream
        case .failed: return .red
        }
    }

    var detail: String {
        switch self {
        case .ready:
            return "Ready when you are, master. Share the screen and name the goal."
        case .acquiring:
            return "Waiting for your screen share. Go to the app you mean once sharing starts."
        case .guiding:
            return "Watching the next step. Stop is always at hand."
        case .needsYou:
            return "A high-risk step is waiting for Allow or Stop. Nothing happens until you choose."
        case .finished:
            return "Finished. The steps below show what I did."
        case .stopped:
            return "Stopped. Nothing more will happen."
        case .failed:
            return "The pilot stopped with a problem. The reason is below."
        }
    }

    var accessibility: String {
        switch self {
        case .ready: return "Ready"
        case .acquiring: return "Waiting for screen sharing"
        case .guiding: return "Guiding you"
        case .needsYou: return "Needs your approval"
        case .finished: return "Finished"
        case .stopped: return "Stopped"
        case .failed: return "Stopped with a problem"
        }
    }
}

private struct PilotReticle: View {
    let status: PilotDeckStatus
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            let angle = reduceMotion ? 0 : now.truncatingRemainder(dividingBy: 8) * 45
            let pulse = reduceMotion ? 0.85 : 0.8 + 0.2 * sin(now * 2.4)
            let scan = reduceMotion ? 0 : sin(now * 1.8) * 34

            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [status.tint.opacity(0.16), Theme.backgroundTop.opacity(0.05)],
                            center: .center,
                            startRadius: 2,
                            endRadius: 54
                        )
                    )
                Circle()
                    .stroke(Theme.accent.opacity(0.2), lineWidth: 1)
                Circle()
                    .trim(from: 0.06, to: 0.38)
                    .stroke(Theme.accent.opacity(0.82), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(angle))
                Circle()
                    .trim(from: 0.56, to: 0.78)
                    .stroke(status.tint.opacity(0.68), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-angle * 0.65))
                Circle()
                    .trim(from: 0, to: 0.24)
                    .stroke(Theme.accent.opacity(0.32), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 5]))
                    .rotationEffect(.degrees(angle * 1.7))
                crosshair
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [.clear, status.tint.opacity(0.56), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: 72, height: 1.5)
                    .offset(y: scan)
                Circle()
                    .fill(status.tint.opacity(0.17 * pulse))
                    .frame(width: 36, height: 36)
                Circle()
                    .stroke(status.tint.opacity(0.32 * pulse), lineWidth: 1)
                    .frame(width: 36, height: 36)
                Image(systemName: status.symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(status.tint)
            }
        }
    }

    private var crosshair: some View {
        ZStack {
            Rectangle()
                .fill(Theme.accent.opacity(0.32))
                .frame(width: 1, height: 92)
            Rectangle()
                .fill(Theme.accent.opacity(0.32))
                .frame(width: 92, height: 1)
            ForEach(0..<4, id: \.self) { i in
                Capsule()
                    .fill(Theme.accent.opacity(0.6))
                    .frame(width: 2, height: 8)
                    .offset(y: -46)
                    .rotationEffect(.degrees(Double(i) * 90))
            }
        }
    }
}
