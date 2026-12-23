import SwiftUI
import ReplayKit
import UIKit
import PhotosUI

struct RootView: View {
    @ObservedObject private var assistant = Assistant.shared
    @ObservedObject private var focusShield = Assistant.shared.focusShield
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = 0

    var body: some View {
        FirstStartGate { TabView(selection: $tab) {
            HUDView().tabItem { Label("Alfred", systemImage: "waveform.circle") }.tag(0)
            MemoryView().tabItem { Label("Memory", systemImage: "brain.head.profile") }.tag(1)
            ReportsView().tabItem { Label("Reports", systemImage: "doc.text.magnifyingglass") }.tag(2)
            SettingsView().tabItem { Label("Settings", systemImage: "gearshape") }.tag(3)
        } }
        .tint(Theme.accent)
        // The sharing sheet and the pilot open from Alfred's own tab, and his name is heard on every tab.
        .onChange(of: assistant.sharingSheet) { _, _ in tab = 0 }
        .onChange(of: assistant.homeAsked) { _, _ in tab = 0 }
        .onChange(of: assistant.pilotRequest) { _, request in if request != nil { tab = 0; assistant.problemNoteAsked = false } }
        .sheet(isPresented: $assistant.problemNoteAsked, onDismiss: { assistant.problemNoteClosed() }) { ProblemNoteView() }
        .sheet(item: $assistant.consentPrompt) { prompt in
            ConsentApprovalSheet(
                prompt: prompt,
                onApprove: { assistant.resolveConsent(true, requestID: prompt.id) },
                onDeny: { assistant.resolveConsent(false, requestID: prompt.id) }
            )
            .interactiveDismissDisabled(true)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .onChange(of: scenePhase) { oldPhase, newPhase in
            if newPhase == .active || oldPhase == .background { SharedScreen.setInFront(true) }
            if newPhase == .active {
                SharedScreen.tidy()
                assistant.appBecameActive()
                Task { await LiveTimer.endExpired() }
            } else if newPhase == .background {
                SharedScreen.setInFront(false)
                assistant.appEnteredBackground()
            }
        }
        .onOpenURL { url in
            if Assistant.asksToListen(url) { Assistant.shared.faceTap() }
        }
        // iOS may say only now that the iPhone is unlocked; what waited for that comes up.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            assistant.runWaiting()
            assistant.focusShieldAccessChanged()
        }
    }
}

/// A scrollable, root-level native approval sheet. It remains available from every tab.
struct ConsentApprovalSheet: View {
    let prompt: ConsentPrompt
    let onApprove: () -> Void
    let onDeny: () -> Void
    @AccessibilityFocusState private var questionFocused: Bool

    var body: some View {
        VStack(spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(prompt.title)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($questionFocused)
                    Text("Review before Alfred proceeds.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(prompt.message)
                        .textSelection(.enabled)
                    if let choice = prompt.choice { ConsentChoiceSwitch(choice: choice) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(action: onApprove) { Text(prompt.approveTitle).frame(maxWidth: .infinity, minHeight: 44) }
                .buttonStyle(.borderedProminent)
            Button(role: .cancel, action: onDeny) { Text("Don't Allow").frame(maxWidth: .infinity, minHeight: 44) }
                .buttonStyle(.bordered)
        }
        .padding()
        .padding(.top, 8)
        .task {
            // VoiceOver moves to the sheet's first control as it lands; move it to the question after that.
            try? await Task.sleep(nanoseconds: 500_000_000)
            questionFocused = true
        }
    }
}

extension Assistant {
    /// The Ask Alfred widget opens alfred://listen. Any other link is ignored: it could come from anyone.
    static func asksToListen(_ url: URL) -> Bool {
        url.scheme == "alfred" && url.host == "listen" && (url.path.isEmpty || url.path == "/") && url.query == nil
    }

    /// What tapping Alfred's face does: stop a busy turn, otherwise listen. The widget URL uses it too,
    /// sometimes before the app is active, so it never refuses an open sheet or drops a waiting action.
    func faceTap() {
        guard consentPrompt == nil, pendingAction == nil || UIApplication.shared.applicationState == .active else { return }
        if phase.tapStops { cancelCurrent(keepWaiting: true) } else { listenNow(greet: false) }
    }
}

extension Assistant.Phase {
    /// A tap on his face stops him in these; in the others it starts listening.
    var tapStops: Bool {
        switch self {
        case .thinking, .speaking, .reading, .preparing, .approving, .executing: return true
        default: return false
        }
    }
}

struct Waveform: View {
    var level: Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var history: [CGFloat] = Array(repeating: 0.04, count: 36)
    var body: some View {
        HStack(spacing: 3) {
            ForEach(history.indices, id: \.self) { i in
                Capsule().fill(LinearGradient(colors: [Theme.accent, Theme.pink], startPoint: .bottom, endPoint: .top).opacity(0.8)).frame(width: 3, height: 3 + history[i] * 36)
            }
        }
        .frame(height: 42)
        .onChange(of: level) { _, v in
            guard !reduceMotion else { return }
            history.removeFirst()
            history.append(CGFloat(v))
        }
    }
}

struct TelemetryBar: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 3)) { _ in
            let b = Telemetry.batteryPercent()
            let charging = Telemetry.charging()
            HStack(spacing: 14) {
                Label(b < 0 ? "--" : "\(b)%", systemImage: charging ? "battery.100.bolt" : "battery.75")
                    .accessibilityLabel(b < 0 ? "Battery unknown" : "Battery \(b) percent\(charging ? ", charging" : "")")
                Label(Telemetry.thermal(), systemImage: "thermometer.medium")
                    .accessibilityLabel("Temperature \(Telemetry.thermal())")
                Label(NetMonitor.shared.status, systemImage: "antenna.radiowaves.left.and.right")
                    .accessibilityLabel("Network \(NetMonitor.shared.status)")
                Label("\(Int(Telemetry.memoryMB())) MB", systemImage: "memorychip")
                    .accessibilityLabel("Alfred is using \(Int(Telemetry.memoryMB())) megabytes of memory")
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            .font(.system(.caption2, design: .monospaced))
            .foregroundStyle(Theme.accent.opacity(0.8))
        }
    }
}

/// Alfred's own icon and caption for screen sharing, with iOS's sharing button spread over all of it. That button's
/// own icon can be black on black, and only iOS's button may open the sharing sheet.
struct ShareTile: View {
    var presses = 0
    var body: some View {
        // Re-checks every second: nothing tells the app when a share begins or ends.
        TimelineView(.periodic(from: .now, by: 1)) { _ in tile(SharedScreen.state) }
    }

    @ViewBuilder private func tile(_ state: ShareState) -> some View {
        let label = Label(caption(state), systemImage: state.isLive ? "rectangle.inset.filled.badge.record" : "rectangle.dashed.badge.record")
            .labelStyle(VerticalLabelStyle())
        Group {
            if state.isImpossible {
                Button { Assistant.shared.tell(state.line) } label: { label }
                    .accessibilityLabel("Screen sharing isn't possible on this install")
            } else {
                label.accessibilityHidden(true).overlay {
                    BroadcastButton(presses: presses).accessibilityLabel(state.isLive ? "Sharing your screen" : "Share your screen")
                }
            }
        }
        .onChange(of: state) { _, new in Assistant.shared.sharingChanged(to: new) }
    }

    private func caption(_ state: ShareState) -> String {
        switch state {
        case .live: return "Sharing"
        case .starting: return "Starting"
        case .noPicture: return "No picture"
        case .noExtension, .noFolder: return "Can't share"
        default: return "Screen"
        }
    }
}

/// iOS's own button for the sharing sheet, with Alfred Screen chosen. It shows nothing itself; ShareTile draws it.
struct BroadcastButton: UIViewRepresentable {
    var presses = 0
    final class Spread: UIView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        override func layoutSubviews() {
            super.layoutSubviews()
            picker.frame = bounds
            for case let button as UIButton in picker.subviews {
                button.setImage(nil, for: .normal)
                button.frame = picker.bounds
                button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            }
        }
    }
    final class Coordinator {
        var last: Int
        init(last: Int) { self.last = last }
    }
    func makeCoordinator() -> Coordinator { Coordinator(last: presses) }
    func makeUIView(context: Context) -> Spread {
        let v = Spread()
        v.picker.preferredExtension = SharedScreen.extensionID
        v.picker.showsMicrophoneButton = false
        v.addSubview(v.picker)
        return v
    }
    func updateUIView(_ uiView: Spread, context: Context) {
        guard context.coordinator.last != presses else { return }
        context.coordinator.last = presses
        DispatchQueue.main.async { Self.press(uiView, tries: 10) }
    }
    /// Waits up to 2 s for a window: the tab may just be coming to the front. A copy SwiftUI only measures
    /// never gets one, so the sheet opens once.
    private static func press(_ view: Spread, tries: Int) {
        guard view.window != nil else {
            if tries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { press(view, tries: tries - 1) } }
            return
        }
        func findButton(in view: UIView) -> UIButton? {
            for subview in view.subviews {
                if let b = subview as? UIButton { return b }
                if let b = findButton(in: subview) { return b }
            }
            return nil
        }
        findButton(in: view.picker)?.sendActions(for: .touchUpInside)
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    @Binding var image: UIImage?
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            parent.image = info[.originalImage] as? UIImage
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

struct HUDView: View {
    @ObservedObject private var a = Assistant.shared
    @ObservedObject private var voice = Assistant.shared.voice
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var focusShield = Assistant.shared.focusShield
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var typed = ""
    @State private var showCamera = false
    @State private var cameraImage: UIImage?
    @State private var showPhotoPicker = false
    @State private var photoPickerItem: PhotosPickerItem?
    @State private var showPilot = false
    @State private var pilotGoal = ""
    @State private var pilotSharesFirst = false
    @State private var pilotAdopted: PilotController?

    var body: some View {
        ZStack {
            Theme.background
                .ignoresSafeArea()
            VStack(spacing: 10) {
                // Two rows where one would squeeze the readings away.
                ViewThatFits(in: .horizontal) {
                    HStack {
                        nameLabel
                        Spacer()
                        TelemetryBar()
                    }
                    VStack(alignment: .leading) {
                        nameLabel
                        TelemetryBar()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .foregroundStyle(Theme.accent)

                Button { tapCore() } label: { CreatureView(phase: a.phase, level: voice.level) }
                    .buttonStyle(.plain)
                    // The floating window starts from this layer, hidden behind the card. Never inside an `if`.
                    .background(FloatingHost().padding(16).accessibilityHidden(true))
                    .accessibilityHint(a.phase.tapStops ? "Stops Alfred" : "Starts listening")

                Text(a.phase.rawValue.uppercased())
                    .font(.system(.caption, design: .monospaced)).tracking(4).foregroundStyle(Theme.accent)
                    .lineLimit(1).minimumScaleFactor(0.3)   // the tracking does not shrink with the letters
                if focusShield.isActive {
                    Label("FOCUS SHIELD ACTIVE", systemImage: "moon.stars.fill")
                        .font(.system(.caption2, design: .monospaced))
                        .tracking(2)
                        .foregroundStyle(Theme.accent)
                        .accessibilityLabel("Focus Shield is active")
                }
                TutorMark()
                if !voice.heard.isEmpty && (a.phase == .heard || a.phase == .listening) {
                    Text("“\(voice.heard)”").font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                // At the accessibility sizes the message scrolls in its share, and the waveform gives up its room.
                if !voice.problem.isEmpty && typeSize.isAccessibilitySize {
                    ViewThatFits(in: .vertical) {
                        wholeProblem
                        ScrollView { wholeProblem }
                    }
                } else {
                    if !voice.problem.isEmpty { problemLabel }
                    Waveform(level: voice.level).accessibilityHidden(true)
                }

                transcript
                jobsList
                controls
                inputBar
            }
            .padding(.horizontal)
            .padding(.bottom, 6)
        }
        .sheet(isPresented: $showCamera, onDismiss: { a.otherSheetClosed() }) {
            CameraPicker(image: $cameraImage).ignoresSafeArea().onAppear { a.otherSheetOpen = true }
        }
        .onChange(of: cameraImage) { _, img in
            guard let img else { return }
            a.ask(typed.isEmpty ? "What am I looking at? Tell me anything useful about it." : typed, image: img, speak: true)
            typed = ""
            cameraImage = nil
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoPickerItem, matching: .images)
        .onChange(of: showPhotoPicker) { _, open in
            if open { a.otherSheetOpen = true; return }
            // Nothing tells when the picker is gone; a question shown while it still slides away could be lost.
            Task {
                try? await Task.sleep(nanoseconds: 700_000_000)
                if !showPhotoPicker && !showCamera { a.otherSheetClosed() }
            }
        }
        .onChange(of: photoPickerItem) { _, item in
            guard let item else { return }
            Task {
                let img = await PhotoLoader.load(item)
                photoPickerItem = nil
                if let img { a.pendingPhoto = img } else { a.addLog("system", "I could not open that photo, master. Might you try another?") }
            }
        }
        // What waited for the pilot to close is presented once its sheet is gone.
        .sheet(isPresented: $showPilot, onDismiss: { a.pilotOpen = false; pilotAdopted = nil; a.runWaiting() }) { PilotView(initialGoal: pilotGoal, sharesFirst: pilotSharesFirst, existing: pilotAdopted) }
        .onAppear { openPilotRequest() }
        .onChange(of: a.pilotRequest) { _, _ in openPilotRequest() }
        .onChange(of: showPilot) { _, open in a.pilotOpen = open }
        .onChange(of: voice.problem) { _, problem in
            if !problem.isEmpty { AccessibilityNotification.Announcement(problem).post() }
        }
    }

    /// Opens the pilot prefilled with a request from the start_pilot tool.
    private func openPilotRequest() {
        guard let request = a.pilotRequest else { return }
        a.pilotRequest = nil
        guard !showPilot else { return }
        pilotGoal = request.goal
        pilotSharesFirst = request.sharesFirst
        pilotAdopted = request.adopted
        showPilot = true
    }

    private func tapCore() {
        if a.phase.tapStops { a.faceTap() } else { announcingRepeat { a.faceTap() } }
    }

    /// `onChange` is silent when a new try ends in the same fault, so that one is announced here.
    private func announcingRepeat(_ attempt: () -> Void) {
        let before = voice.problem
        attempt()
        if !before.isEmpty && voice.problem == before { AccessibilityNotification.Announcement(before).post() }
    }

    private var nameLabel: some View {
        Text(settings.name.uppercased()).font(.system(.title2, design: .monospaced).bold()).tracking(6).lineLimit(1).minimumScaleFactor(0.6)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(a.log.suffix(40)) { line in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.who.uppercased()).font(.system(.caption2, design: .monospaced)).foregroundStyle(line.who == "you" ? Theme.mutedText : Theme.accent)
                            Text(line.text).font(.callout).foregroundStyle(Theme.text).textSelection(.enabled)
                            if line.id == a.log.last?.id && line.who != "you" { UndoButton() }
                        }
                        .id(line.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: a.log.count) { _, _ in
                if let last = a.log.last { withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
            .onAppear { if let last = a.log.last { proxy.scrollTo(last.id, anchor: .bottom) } }
        }
        .frame(maxHeight: .infinity)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14).stroke(Theme.accent.opacity(0.3)))
    }

    @ViewBuilder private var jobsList: some View {
        if !a.jobs.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(a.jobs.prefix(3)) { job in
                    HStack {
                        Text("⧗ \(job.title)").lineLimit(1)
                        Spacer()
                        if job.status == "Working…" {
                            Button { a.cancelJob(job.id) } label: { Text("Stop").font(.caption).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                                .accessibilityLabel("Stop \(job.title)")
                        } else {
                            Text("done").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                }
            }
        }
    }

    private var problemLabel: some View {
        Label(voice.problem, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Theme.warning)
    }

    private var wholeProblem: some View {
        problemLabel.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var controlsRowOne: some View {
        Button { announcingRepeat { a.listenNow(greet: false) } } label: { Label("Talk", systemImage: "mic.fill") }
        Button { a.cancelCurrent() } label: { Label("Stop", systemImage: "stop.fill") }
            .accessibilityLabel("Stop Alfred")
        Button { showCamera = true } label: { Label("Look", systemImage: "camera.fill") }
            .accessibilityHint("Takes a photo for Alfred to look at")
        Button { showPhotoPicker = true } label: { Label("Photo", systemImage: "photo.fill") }
            .accessibilityHint("Picks a photo from your library to ask about")
    }

    @ViewBuilder private var controlsRowTwo: some View {
        ShareTile(presses: a.sharingSheet)
        Button { a.runBriefing() } label: { Label("Briefing", systemImage: "sun.max.fill") }
        Button {
            // A run started by voice that still waits is shown, not joined by a second one.
            pilotAdopted = a.roamingPilot
            pilotGoal = a.roamingPilot?.goal ?? ""
            pilotSharesFirst = false
            showPilot = true
        } label: { Label("Pilot", systemImage: "scope") }
            .accessibilityHint("Opens the screen pilot")
    }

    /// One row while seven 44-point buttons fit across, otherwise two.
    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                controlsRowOne
                controlsRowTwo
            }
            VStack(spacing: 4) {
                HStack(spacing: 4) { controlsRowOne }
                HStack(spacing: 4) { controlsRowTwo }
            }
        }
        .labelStyle(VerticalLabelStyle())
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .foregroundStyle(Theme.accent)
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let photo = a.pendingPhoto {
                PhotoAttachmentChip(image: photo) { a.pendingPhoto = nil }
            }
            inputRow
        }
    }

    private var inputRow: some View {
        HStack {
            TextField("Type to \(settings.name)…", text: $typed, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.send)
                .onSubmit { send() }
            Button { send() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Send")
            Menu {
                Button("Work on it in the background") { let t = typed; typed = ""; if !t.isEmpty { a.startJob(t) } }
                Button("Ask about my latest screenshot") {
                    let q = typed.isEmpty ? "What's in my latest screenshot?" : typed
                    typed = ""
                    Task { if let shot = await SharedScreen.latestScreenshot() { a.ask(q, image: shot.image) } else { a.addLog("system", "No screenshot found (or Photos access is off).") } }
                }
            } label: { Image(systemName: "ellipsis.circle").font(.title2).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
            .accessibilityLabel("More options")
        }
        .foregroundStyle(Theme.accent)
    }

    private func send() {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        // A photo with no words still gets a question; the photo stays put if nothing is asked.
        let prompt = t.isEmpty && a.pendingPhoto != nil ? "What am I looking at? Tell me anything useful about it." : t
        guard !prompt.isEmpty else { return }
        typed = ""
        a.ask(prompt)
    }
}

struct VerticalLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 3) {
            configuration.icon.font(.title3)
            configuration.title.font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(minWidth: 44, idealWidth: 44, minHeight: 44).contentShape(Rectangle())
    }
}
