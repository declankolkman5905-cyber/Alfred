import Foundation
import SwiftUI
import UIKit
import Speech
import AVFoundation

struct LogLine: Identifiable, Hashable {
    let id = UUID()
    let who: String
    let text: String
}

struct BackgroundJob: Identifiable {
    let id: UUID
    let title: String
    var status: String
    var task: Task<Void, Never>?
}

/// The coordinator: wake word → understand → act → speak.
@MainActor
final class Assistant: ObservableObject {
    static let shared = Assistant()

    enum Phase: String {
        case sleeping = "Standing by", listening = "Listening", heard = "Yes?", thinking = "Thinking", speaking = "Speaking"
    }

    @Published var phase: Phase = .sleeping
    @Published var log: [LogLine] = []
    @Published var jobs: [BackgroundJob] = []
    @Published var pendingAction: PendingAction?
    @Published var micReady = false

    let voice = VoiceEngine()
    let settings = Settings.shared
    private var current: Task<Void, Never>?
    private var booted = false
    private var promptedOnce = false

    init() {
        voice.onWake = { [weak self] in self?.phase = .heard }
        voice.onCommand = { [weak self] text in self?.heardCommand(text) }
        voice.onSilence = { [weak self] in self?.heardNothing() }
    }

    func boot() {
        guard !booted else { return }
        booted = true
        _ = LocationService.shared
        _ = NetMonitor.shared
        CustomAgents.ensureDefaults()
        Task { [weak self] in
            await Notify.requestPermission()
            await self?.scheduleBriefing()
        }
        VoiceEngine.requestPermissions { [weak self] ok in
            guard let self = self else { return }
            self.micReady = ok
            if !ok {
                self.addLog("system", "Microphone or speech recognition is off. Turn them on in Settings › Apps › Jarvis.")
            } else if self.settings.alwaysListen {
                self.voice.start()
                self.phase = .listening
            }
        }
    }

    func appBecameActive() {
        if let a = pendingAction { pendingAction = nil; UIApplication.shared.open(a.url) }
        if settings.alwaysListen && micReady && !voice.isRunning { voice.start(); phase = .listening }
        briefingIfDue()
    }

    // MARK: input
    /// Called by "Talk to Jarvis" (Siri, Action button, Vocal Shortcuts) and the talk button.
    func listenNow(greet: Bool = true) {
        voice.stopSpeaking()
        current?.cancel()
        promptedOnce = true
        let go = { [weak self] in
            guard let self = self else { return }
            self.phase = .listening
            self.voice.listenForCommand()
        }
        guard micReady else {
            VoiceEngine.requestPermissions { [weak self] ok in self?.micReady = ok; if ok { go() } }
            return
        }
        if greet {
            phase = .speaking
            voice.speak(["Yes?", "At your service.", "Go ahead."].randomElement() ?? "Yes?") { go() }
        } else {
            go()
        }
    }

    private func heardCommand(_ text: String) {
        promptedOnce = false
        addLog("you", text)
        run(text, speak: true)
    }

    /// Wake word with nothing after it: answer once, then go back to standing by.
    private func heardNothing() {
        if promptedOnce {
            promptedOnce = false
            phase = settings.alwaysListen ? .listening : .sleeping
            voice.resume()
            return
        }
        promptedOnce = true
        phase = .speaking
        voice.speak(["Yes?", "At your service.", "I'm listening."].randomElement() ?? "Yes?") { [weak self] in
            self?.phase = .listening
            self?.voice.listenForCommand(timeout: 6)
        }
    }

    /// Typed requests (and camera/screen questions) from the app.
    func ask(_ text: String, image: UIImage? = nil, speak: Bool = false) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        addLog("you", t)
        let img = image?.jpegBase64().map { ImageInput(mime: "image/jpeg", base64: $0) }
        run(t, speak: speak, image: img)
    }

    func run(_ text: String, speak: Bool, image: ImageInput? = nil) {
        current?.cancel()
        promptedOnce = false
        phase = .thinking
        current = Task { [weak self] in
            guard let self = self else { return }
            let out = await self.process(text, image: image)
            if Task.isCancelled { return }
            if !out.text.isEmpty { self.addLog(self.settings.name, out.text) }
            if speak && !out.text.isEmpty { self.respond(out) } else { self.finish(out, spoken: false) }
        }
    }

    func cancelCurrent() {
        current?.cancel()
        voice.stopSpeaking()
        phase = settings.alwaysListen ? .listening : .sleeping
        voice.resume()
    }

    /// Answers without opening the app (used by the "Ask Jarvis" shortcut action).
    func answer(_ text: String, speak: Bool) async -> String {
        addLog("you", text)
        let out = await process(text, image: nil)
        addLog(settings.name, out.text)
        if let a = out.actions.first { perform(a) }
        let spoken = Agent.speakable(out.text)
        if speak { voice.speak(spoken) }
        return spoken
    }

    private func localCommand(_ text: String) -> String? {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        if ["stop", "cancel", "never mind", "nevermind", "that's all", "thats all", "thanks", "thank you", "goodbye", "bye", "no thanks"].contains(t) {
            return "Very good."
        }
        if ["stop listening", "go to sleep", "sleep mode", "mute"].contains(t) {
            settings.alwaysListen = false
            return "Going quiet. Tap the core, or say Talk to \(settings.name) to Siri, when you need me."
        }
        if ["start listening", "wake up", "always listen"].contains(t) {
            settings.alwaysListen = true
            voice.start()
            return "Listening for my name again."
        }
        return nil
    }

    private func process(_ text: String, image: ImageInput?) async -> AgentOutcome {
        if let quick = localCommand(text) { return AgentOutcome(text: quick, actions: []) }
        do {
            await MemoryStore.shared.compact { history in
                (try? await LLM.quick("Summarize these past exchanges between a user and their assistant in 2-4 sentences of useful long-term context (facts, plans, preferences, open items). Third person, no preamble.\n\n" + history)) ?? ""
            }
            let out = try await Agent.run(text, image: image)
            MemoryStore.shared.addTurn(text, out.text)
            return out
        } catch is CancellationError {
            return AgentOutcome(text: "", actions: [])
        } catch {
            return AgentOutcome(text: (error as? JarvisError)?.message ?? "Something went wrong: \(error.localizedDescription)", actions: [])
        }
    }

    // MARK: output
    private func respond(_ out: AgentOutcome) {
        let spoken = Agent.speakable(out.text)
        guard !spoken.isEmpty else { finish(out, spoken: true); return }
        phase = .speaking
        voice.speak(String(spoken.prefix(1500))) { [weak self] in self?.finish(out, spoken: true) }
    }

    private func finish(_ out: AgentOutcome, spoken: Bool) {
        if let a = out.actions.first { perform(a) }
        let asked = out.text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
        if spoken && settings.followUp && asked && out.actions.isEmpty {
            promptedOnce = true
            phase = .listening
            voice.listenForCommand(timeout: 6)
        } else {
            phase = settings.alwaysListen && voice.isRunning ? .listening : .sleeping
            if spoken || voice.mode == .busy { voice.resume() }
        }
    }

    /// Opens a link/app now if Jarvis is on screen; otherwise sends a tap-to-continue notification.
    func perform(_ a: PendingAction) {
        if UIApplication.shared.applicationState == .active {
            UIApplication.shared.open(a.url)
        } else {
            pendingAction = a
            let name = settings.name
            Task {
                await Notify.schedule(title: "\(name): tap to continue", body: a.label, at: Date().addingTimeInterval(1), info: ["url": a.url.absoluteString])
            }
        }
    }

    func handleNotification(_ info: [String: String]) {
        if let u = info["url"], let url = URL(string: u) {
            pendingAction = nil
            UIApplication.shared.open(url)
        }
        if info["briefing"] != nil { runBriefing() }
        if let job = info["job"] { addLog("system", job) }
    }

    func addLog(_ who: String, _ text: String) {
        log.append(LogLine(who: who, text: text))
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }

    // MARK: routines
    func scheduleBriefing() async {
        if settings.briefingOn {
            await Notify.daily(hour: settings.briefingHour, id: "briefing", title: "Good morning",
                               body: "Tap for your \(settings.name) briefing.", info: ["briefing": "1"])
        } else {
            Notify.cancel("briefing")
        }
    }

    private var todayKey: String { Date().formatted(.iso8601.year().month().day()) }

    private func briefingIfDue() {
        guard settings.briefingOn, UserDefaults.standard.string(forKey: "lastBriefing") != todayKey,
              Calendar.current.component(.hour, from: Date()) >= settings.briefingHour,
              Calendar.current.component(.hour, from: Date()) < 12 else { return }
        runBriefing()
    }

    func runBriefing() {
        UserDefaults.standard.set(todayKey, forKey: "lastBriefing")
        let topics = settings.newsTopics.isEmpty ? "the top stories" : settings.newsTopics
        addLog("you", "Morning briefing")
        run("Give me my morning briefing: greet me, today's date, the weather here, my calendar for today, reminders due today, and two or three headlines about \(topics). Keep it under 45 seconds when spoken.", speak: true)
    }

    // MARK: background tasks you can watch and cancel
    func startJob(_ prompt: String) {
        let id = UUID()
        jobs.insert(BackgroundJob(id: id, title: String(prompt.prefix(70)), status: "Working…", task: nil), at: 0)
        let name = settings.name
        let t = Task { [weak self] in
            let result: String
            do { result = try await Agent.run(prompt, maxSteps: 12, useHistory: false).text }
            catch is CancellationError { result = "Cancelled." }
            catch { result = (error as? JarvisError)?.message ?? error.localizedDescription }
            self?.updateJob(id, status: result)
            self?.addLog("\(name) (task)", result)
            await Notify.schedule(title: "\(name) finished a task", body: String(result.prefix(180)), at: Date().addingTimeInterval(1), info: ["job": result])
        }
        if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].task = t }
    }
    func cancelJob(_ id: UUID) {
        if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].task?.cancel(); jobs[i].status = "Cancelled." }
    }
    private func updateJob(_ id: UUID, status: String) {
        if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].status = status }
    }

    // MARK: diagnostics
    func selfTest() async -> String {
        var lines: [String] = []
        lines.append(settings.apiKey.isEmpty && settings.provider != .custom ? "❌ No API key saved" : "✅ API key saved")
        do {
            let r = try await LLM.quick("Reply with exactly one word: Online")
            lines.append("✅ AI brain (\(settings.modelList.first ?? "?")): \(r.prefix(30))")
        } catch {
            lines.append("❌ AI brain: \((error as? JarvisError)?.message ?? error.localizedDescription)")
        }
        lines.append((await Web.search("weather today")).hasPrefix("1.") ? "✅ Web search" : "⚠️ Web search limited (Wikipedia fallback)")
        lines.append((await Web.news("")).hasPrefix("Top") ? "✅ News" : "⚠️ News unavailable")
        lines.append(SFSpeechRecognizer.authorizationStatus() == .authorized ? "✅ Speech recognition" : "⚠️ Speech recognition not allowed")
        lines.append(AVAudioApplication.shared.recordPermission == .granted ? "✅ Microphone" : "⚠️ Microphone not allowed")
        lines.append(SharedScreen.container != nil ? "✅ Screen sharing link ready" : "⚠️ Screen sharing can't connect (app group missing); screenshots still work")
        lines.append(voice.isRunning ? "✅ Listening for: \(settings.wakeList.joined(separator: ", "))" : "⏸ Not listening right now")
        return lines.joined(separator: "\n")
    }
}
