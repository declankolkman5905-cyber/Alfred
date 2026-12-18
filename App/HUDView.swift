import SwiftUI
import ReplayKit
import UIKit

/// Alfred's colors: Iron Man gold and red.
enum AlfredTheme {
    static let gold = Color(red: 1.0, green: 0.78, blue: 0.22)
    static let lightGold = Color(red: 1.0, green: 0.9, blue: 0.55)
    static let red = Color(red: 0.86, green: 0.12, blue: 0.08)
    static let ember = Color(red: 1.0, green: 0.55, blue: 0.12)
    static let backgroundBottom = Color(red: 0.14, green: 0.02, blue: 0.01)
}

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        TabView {
            HUDView().tabItem { Label("Alfred", systemImage: "waveform.circle") }
            MemoryView().tabItem { Label("Memory", systemImage: "brain.head.profile") }
            ReportsView().tabItem { Label("Reports", systemImage: "doc.text.magnifyingglass") }
            SettingsView().tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .tint(AlfredTheme.gold)
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active { Assistant.shared.appBecameActive() }
        }
    }
}

/// The glowing core: color shows the state, size pulses with your voice.
struct ReactorCore: View {
    var phase: Assistant.Phase
    var level: Float

    private var color: Color {
        switch phase {
        case .sleeping: return AlfredTheme.gold.opacity(0.55)
        case .listening: return AlfredTheme.gold
        case .heard: return AlfredTheme.lightGold
        case .thinking: return AlfredTheme.red
        case .speaking: return AlfredTheme.ember
        }
    }
    private var speed: Double {
        switch phase {
        case .thinking: return 3
        case .speaking: return 1.8
        case .sleeping: return 0.4
        default: return 1
        }
    }

    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let pulse = CGFloat(level)
            ZStack {
                ForEach(0..<4, id: \.self) { i in
                    let dir: Double = i % 2 == 0 ? 45 : -70
                    let size = CGFloat(230 - i * 40)
                    Circle()
                        .trim(from: 0, to: 0.72 - Double(i) * 0.12)
                        .stroke(color.opacity(0.95 - Double(i) * 0.18), style: StrokeStyle(lineWidth: CGFloat(5 - i), lineCap: .round))
                        .frame(width: size, height: size)
                        .rotationEffect(.degrees(t * dir * speed + Double(i) * 40))
                }
                Circle().stroke(AlfredTheme.red.opacity(0.35), lineWidth: 1).frame(width: 262, height: 262)
                Circle()
                    .fill(RadialGradient(colors: [.white, color, color.opacity(0)], center: .center, startRadius: 2, endRadius: 60 + pulse * 40))
                    .frame(width: 120 + pulse * 60, height: 120 + pulse * 60)
                    .shadow(color: color, radius: 18 + pulse * 30)
            }
        }
        .frame(width: 280, height: 280)
    }
}

struct Waveform: View {
    var level: Float
    @State private var history: [CGFloat] = Array(repeating: 0.04, count: 36)
    var body: some View {
        HStack(spacing: 3) {
            ForEach(history.indices, id: \.self) { i in
                Capsule().fill(AlfredTheme.gold.opacity(0.75)).frame(width: 3, height: 3 + history[i] * 36)
            }
        }
        .frame(height: 42)
        .onChange(of: level) { _, v in
            history.removeFirst()
            history.append(CGFloat(v))
        }
    }
}

struct TelemetryBar: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 3)) { _ in
            let b = Telemetry.batteryPercent()
            HStack(spacing: 14) {
                Label(b < 0 ? "--" : "\(b)%", systemImage: Telemetry.charging() ? "battery.100.bolt" : "battery.75")
                Label(Telemetry.thermal(), systemImage: "thermometer.medium")
                Label(NetMonitor.shared.status, systemImage: "antenna.radiowaves.left.and.right")
                Label("\(Int(Telemetry.memoryMB())) MB", systemImage: "memorychip")
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(AlfredTheme.gold.opacity(0.8))
        }
    }
}

/// Starts iOS screen sharing to "Alfred Screen" so Alfred can see any app.
struct BroadcastButton: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let v = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        v.preferredExtension = SharedScreen.extensionID
        v.showsMicrophoneButton = false
        return v
    }
    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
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
    @State private var typed = ""
    @State private var showCamera = false
    @State private var cameraImage: UIImage?

    var body: some View {
        ZStack {
            LinearGradient(colors: [.black, AlfredTheme.backgroundBottom], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 10) {
                HStack {
                    Text(settings.name.uppercased()).font(.system(.title2, design: .monospaced).bold()).tracking(6)
                    Spacer()
                    TelemetryBar()
                }
                .foregroundStyle(AlfredTheme.gold)

                Button { tapCore() } label: { ReactorCore(phase: a.phase, level: voice.level) }
                    .buttonStyle(.plain)

                Text(a.phase.rawValue.uppercased())
                    .font(.system(.caption, design: .monospaced)).tracking(4).foregroundStyle(AlfredTheme.gold)
                if !voice.heard.isEmpty && (a.phase == .heard || a.phase == .listening) {
                    Text("“\(voice.heard)”").font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                if !voice.problem.isEmpty { Text(voice.problem).font(.footnote).foregroundStyle(.orange) }
                Waveform(level: voice.level)

                transcript
                jobsList
                controls
                inputBar
            }
            .padding(.horizontal)
            .padding(.bottom, 6)
        }
        .sheet(isPresented: $showCamera) { CameraPicker(image: $cameraImage).ignoresSafeArea() }
        .onChange(of: cameraImage) { _, img in
            guard let img else { return }
            a.ask(typed.isEmpty ? "What am I looking at? Tell me anything useful about it." : typed, image: img, speak: true)
            typed = ""
            cameraImage = nil
        }
    }

    private func tapCore() {
        switch a.phase {
        case .thinking, .speaking: a.cancelCurrent()
        default: a.listenNow(greet: false)
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(a.log.suffix(40)) { line in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.who.uppercased()).font(.system(size: 10, design: .monospaced)).foregroundStyle(line.who == "you" ? Color.gray : AlfredTheme.gold)
                            Text(line.text).font(.callout).textSelection(.enabled)
                        }
                        .id(line.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: a.log.count) { _, _ in
                if let last = a.log.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
        .frame(maxHeight: .infinity)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14).stroke(AlfredTheme.gold.opacity(0.3)))
    }

    @ViewBuilder private var jobsList: some View {
        if !a.jobs.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(a.jobs.prefix(3)) { job in
                    HStack {
                        Text("⧗ \(job.title)").lineLimit(1)
                        Spacer()
                        if job.status == "Working…" {
                            Button("Stop") { a.cancelJob(job.id) }.font(.caption)
                        } else {
                            Text("done").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 18) {
            Button { a.listenNow(greet: false) } label: { Label("Talk", systemImage: "mic.fill") }
            Button { a.cancelCurrent() } label: { Label("Stop", systemImage: "stop.fill") }
            Button { showCamera = true } label: { Label("Look", systemImage: "camera.fill") }
            VStack(spacing: 0) {
                BroadcastButton().frame(width: 30, height: 30)
                Text(SharedScreen.isLive ? "Sharing" : "Screen").font(.system(size: 9))
            }
            Button { a.runBriefing() } label: { Label("Brief", systemImage: "sun.max.fill") }
        }
        .labelStyle(VerticalLabelStyle())
        .foregroundStyle(AlfredTheme.gold)
    }

    private var inputBar: some View {
        HStack {
            TextField("Type to \(settings.name)…", text: $typed, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.send)
                .onSubmit { send() }
            Button { send() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
            Menu {
                Button("Run as background task") { let t = typed; typed = ""; if !t.isEmpty { a.startJob(t) } }
                Button("Ask about my latest screenshot") {
                    let q = typed.isEmpty ? "What's in my latest screenshot?" : typed
                    typed = ""
                    Task { if let img = await SharedScreen.latestScreenshot() { a.ask(q, image: img) } else { a.addLog("system", "No screenshot found (or Photos access is off).") } }
                }
            } label: { Image(systemName: "ellipsis.circle").font(.title2) }
        }
        .foregroundStyle(AlfredTheme.gold)
    }

    private func send() {
        let t = typed
        typed = ""
        a.ask(t)
    }
}

struct VerticalLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 3) {
            configuration.icon.font(.title3)
            configuration.title.font(.system(size: 9))
        }
    }
}
