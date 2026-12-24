import SwiftUI
import UltronKit

/// The screen pilot: Jarvis watches the shared screen and guides the owner one step at a time.
struct PilotView: View {
    @StateObject private var pilot: PilotController
    /// An existing run is being shown; its confirmation waits until this sheet has arrived.
    private let adopted: Bool
    @State private var arrived = false
    /// A goal to prefill, such as one from the start_pilot tool.
    var initialGoal = ""
    /// Sharing is off: open iOS's sheet and begin once another app can be seen.
    var sharesFirst = false
    @State private var goal = ""
    @State private var presses = 0
    @Environment(\.dismiss) private var dismiss

    init(initialGoal: String = "", sharesFirst: Bool = false, existing: PilotController? = nil) {
        self.initialGoal = initialGoal
        self.sharesFirst = sharesFirst
        adopted = existing != nil
        _pilot = StateObject(wrappedValue: existing ?? PilotController())
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                // Re-checks screen sharing every second.
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    // Scrolls, because on a small iPhone the sharing help was cut off with dots.
                    ScrollView { content(SharedScreen.state) }
                }
            }
            // Pinned below the content, so no amount of text or Dynamic Type can push it off screen.
            .safeAreaInset(edge: .bottom) {
                if pilot.running || pilot.waiting { stopButton }
            }
            .navigationTitle("Pilot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { pilot.stop(); dismiss() }
                }
            }
        }
        .tint(Theme.accent)
        .interactiveDismissDisabled(pilot.running)
        .sheet(item: !adopted || arrived ? $pilot.confirmation : .constant(nil)) { request in
            PilotConfirmView(request: request, allow: { pilot.allow(request.id) }, stop: { pilot.stop() })
                .interactiveDismissDisabled()
                // A sheet that goes away unanswered declines its own request only, never a newer one.
                .onDisappear { pilot.resolveConfirmation(request.id, allowed: false) }
        }
        .onAppear {
            let seed = goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? initialGoal.trimmingCharacters(in: .whitespacesAndNewlines)
                : goal
            if goal.isEmpty { goal = initialGoal }
            // A sheet opened over one that is still sliding up can be lost.
            if adopted { DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { arrived = true } }
            if sharesFirst && !SharedScreen.state.isImpossible && !SharedScreen.state.isRunning {
                pilot.startWhenShared(goal: seed)
                // The pilot's own sheet has to be up before iOS's can open over it.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    presses += 1
                }
            }
        }
        // Leaving the pilot stops it: the confirmation sheet lives here.
        .onDisappear { pilot.stop() }
    }

    private func content(_ state: ShareState) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PilotDeckView(pilot: pilot, displayGoal: goal.isEmpty ? initialGoal : goal)

            if let outcome = pilot.outcome { outcomeBanner(outcome) }

            if !state.isLive && !pilot.running { sharingHelp(state) }
            if state.isLive && pilot.waiting {
                Text("Sharing is on, master. Go to the app you mean and I'll begin there.")
                    .font(.callout).foregroundStyle(Theme.highlight)
            }

            HStack {
                TextField("What should Alfred help you do?", text: $goal, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.roundedBorder)
                    .disabled(pilot.running || pilot.waiting)
                // Begins at the first picture of another app: what is shared right now is this screen.
                Button("Start") { pilot.startWhenShared(goal: goal) }
                    .buttonStyle(.borderedProminent)
                    .disabled(pilot.running || pilot.waiting || !state.isLive || goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let spoken = pilot.spoken {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(Settings.shared.name.uppercased()) SAID").font(.system(.caption2, design: .monospaced)).foregroundStyle(Theme.mutedText)
                    // Short lines show in full; a long one scrolls in a capped box.
                    ViewThatFits(in: .vertical) {
                        spokenText(spoken)
                        ScrollView { spokenText(spoken) }
                    }
                    .frame(maxHeight: 120)
                }
            }

            stepList
        }
        .padding()
        .foregroundStyle(Theme.text)
    }

    /// The reason the last run ended, shown in one clear block under the deck.
    private func outcomeBanner(_ text: String) -> some View {
        let tone = endingTone
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: endingSymbol)
                .font(.headline)
                .foregroundStyle(tone)
                .accessibilityHidden(true)
            Text(text)
                .font(.headline)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tone.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(tone.opacity(0.5), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(endingWord). \(text)")
    }

    private var endingTone: Color {
        switch pilot.ending {
        case .finished?: return Theme.mint
        case .stopped?: return Theme.buttercream
        case .failed?: return .red
        case nil: return Theme.accent
        }
    }

    private var endingSymbol: String {
        switch pilot.ending {
        case .finished?: return "checkmark.circle.fill"
        case .stopped?: return "stop.circle.fill"
        case .failed?: return "exclamationmark.triangle.fill"
        case nil: return "info.circle.fill"
        }
    }

    private var endingWord: String {
        switch pilot.ending {
        case .finished?: return "Finished"
        case .stopped?: return "Stopped"
        case .failed?: return "Error"
        case nil: return "Pilot"
        }
    }

    private func spokenText(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var stopButton: some View {
        Button(role: .destructive) { pilot.stop() } label: {
            Label("STOP", systemImage: "stop.fill")
                .font(.title.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, minHeight: 64)
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .accessibilityLabel("Emergency stop")
        .accessibilityHint("Stops the pilot at once. Nothing more will happen.")
        .padding([.horizontal, .bottom])
        .padding(.top, 8)
        .background(Theme.background)
    }

    private func sharingHelp(_ state: ShareState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("I can't see your screen", systemImage: "rectangle.on.rectangle.slash")
                .font(.headline).foregroundStyle(Theme.warning)
            Text(state.line).font(.callout)
            if pilot.waiting {
                Text("Tap Start Broadcast (Start Sharing on iOS 27), then go to the app you mean. I'll begin by myself, master.")
                    .font(.callout).foregroundStyle(Theme.highlight)
            }
            if !state.isImpossible {
                Text("If the button below doesn't open a sheet: Control Center, long-press Screen Recording, choose “Alfred Screen”, then Start Broadcast (Start Sharing on iOS 27).")
                    .font(.footnote).foregroundStyle(Theme.mutedText)
            }
            ShareTile(presses: presses).foregroundStyle(Theme.accent)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).stroke(Theme.warning.opacity(0.5)))
    }

    @ViewBuilder private var stepList: some View {
        if pilot.entries.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: emptyStepsSymbol)
                    .font(.title3)
                    .foregroundStyle(Theme.accent.opacity(0.85))
                Text(emptyStepsMessage)
                    .font(.callout)
                    .foregroundStyle(Theme.mutedText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14).stroke(Theme.accent.opacity(0.3)))
            .accessibilityElement(children: .combine)
            if pilot.ending == nil && !pilot.waiting && !pilot.running {
                Text("Try: “Play the next song.”")
                    .font(.footnote)
                    .foregroundStyle(Theme.mutedText)
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(pilot.entries, id: \.step) { entry in
                        HStack(spacing: 10) {
                            Text("\(entry.step)").font(.system(.callout, design: .monospaced)).frame(width: 24, alignment: .trailing)
                            Text(Self.actionName(entry.action)).font(.callout)
                            Spacer()
                            Text(entry.risk?.rawValue ?? "–").font(.caption).foregroundStyle(Self.riskColor(entry.risk))
                            Text(entry.decision.rawValue).font(.caption).foregroundStyle(Theme.mutedText)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 160, maxHeight: .infinity)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 14).stroke(Theme.accent.opacity(0.3)))
        }
    }

    private var emptyStepsSymbol: String {
        if pilot.waiting { return "rectangle.dashed.badge.record" }
        if pilot.running { return "eye" }
        return "list.number"
    }

    private var emptyStepsMessage: String {
        if pilot.waiting { return "Waiting for screen sharing. Once another app is visible, I'll begin, master." }
        if pilot.running { return "Watching your screen for the next step…" }
        switch pilot.ending {
        case .failed?: return "The pilot stopped before taking any steps. Read the reason above."
        case .stopped?: return "No steps were taken in that run."
        case .finished?: return "No steps were needed."
        case nil: return "No steps yet. Share your screen, then tell me what to do."
        }
    }

    private static func actionName(_ name: String?) -> String {
        switch name {
        case "point": return "Point"
        case "open_url": return "Open link"
        case "run_shortcut": return "Run Shortcut"
        case "say": return "Say"
        case "wait": return "Wait"
        case "done": return "Done"
        case let other?: return other
        case nil: return "–"
        }
    }

    private static func riskColor(_ risk: PilotRisk?) -> Color {
        switch risk {
        case .low: return Theme.mint
        case .medium: return Theme.buttercream
        case .high, nil: return Theme.warning
        }
    }
}

/// Asks the owner to allow one high-risk step.
struct PilotConfirmView: View {
    let request: PilotController.Confirmation
    let allow: () -> Void
    let stop: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            // The request scrolls; Allow and Stop stay pinned below it at any text size.
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label("Allow this step?", systemImage: "exclamationmark.shield")
                        .font(.title2.bold()).foregroundStyle(Theme.warning)
                    Text(request.summary).font(.body).foregroundStyle(Theme.text)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Alfred is asking because:").font(.subheadline).foregroundStyle(Theme.mutedText)
                        ForEach(request.reasons, id: \.self) { reason in
                            Label(reason, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Theme.text)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .safeAreaInset(edge: .bottom) { buttons }
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            Button { allow() } label: {
                Text("Allow").font(.headline).lineLimit(1).minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel("Allow this step")
            Button(role: .destructive) { stop() } label: {
                Label("Stop", systemImage: "stop.fill").font(.headline).lineLimit(1).minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .accessibilityLabel("Stop the pilot")
        }
        .padding([.horizontal, .bottom])
        .padding(.top, 8)
        .background(Theme.background)
    }
}
