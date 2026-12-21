import Foundation
import SwiftUI
import UIKit
import Speech
import AVFoundation
import LocalAuthentication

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

/// The native approval prompt currently awaiting the owner's response.
struct ConsentPrompt: Identifiable {
    let id: UUID
    let title: String
    let message: String
    let approveTitle: String
}

/// The coordinator: wake word → understand → act → speak.
@MainActor
final class Assistant: ObservableObject {
    static let shared = Assistant()

    enum Phase: String {
        case sleeping = "Standing by"
        case listening = "Listening"
        case heard = "Yes?"
        case reading = "Reviewing information"
        case thinking = "Thinking"
        case preparing = "Preparing action"
        case approving = "Awaiting approval"
        case executing = "Executing action"
        case speaking = "Speaking"
    }

    @Published var phase: Phase = .sleeping
    @Published var log: [LogLine] = []
    @Published var jobs: [BackgroundJob] = []
    @Published var pendingAction: PendingAction?
    @Published var consentPrompt: ConsentPrompt?
    @Published var micReady = false
    /// A goal for the screen pilot; the HUD opens PilotView prefilled with it, then clears it.
    @Published var pilotRequest: String?
    /// A photo the owner picked for the next question. Memory only; it is used once, then dropped.
    @Published var pendingPhoto: UIImage?
    /// Whether the pilot sheet is open (the HUD keeps it current).
    var pilotOpen = false
    /// True while a pilot run owns the shared voice: wake words and spoken turns wait until it ends.
    private(set) var pilotActive = false

    let voice = VoiceEngine()
    let settings = Settings.shared
    private var current: Task<Void, Never>?
    private var consentContinuation: CheckedContinuation<Bool, Never>?
    private var consentRequestID: UUID?
    private var booted = false
    private var promptedOnce = false
    /// "Alfred" woke us and the tea greeting is due before the next spoken turn.
    private var greetNext = false
    /// Bumped whenever a turn is cancelled or replaced, so a finished greeting doesn't resume a stale one.
    private var turn = 0

    init() {
        voice.onWake = { [weak self] in
            guard let self = self else { return }
            // Never greet over speech (phase is still .speaking then) or during a pilot run.
            self.greetNext = self.settings.teaGreeting && !self.pilotActive && self.phase != .speaking && self.voice.wakeWord == "alfred"
            self.phase = .heard
        }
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
            await ButlerReminders.refreshSigningReminder()
            await self?.scheduleBriefing()
        }
        VoiceEngine.requestPermissions { [weak self] ok in
            guard let self = self else { return }
            self.micReady = ok
            if !ok {
                self.addLog("system", "Microphone or speech recognition is off. Turn them on in Settings › Apps › Alfred.")
            } else if self.settings.alwaysListen {
                self.voice.start()
                self.phase = .listening
            }
        }
    }

    func appBecameActive() {
        guard !pilotActive else { return }   // pilotEnded() runs these once the run is over
        if let action = pendingAction {
            pendingAction = nil
            phase = .preparing
            open(action)
            // Do not restart listening or begin a briefing while the action awaits approval.
        } else {
            if consentPrompt == nil { resumeListeningIfNeeded() }
            briefingIfDue()
        }
        Task { await ButlerReminders.refreshSigningReminder() }
    }

    /// Restores the recognizer after returning from another app or finishing a prepared action.
    /// isRunning alone is not enough: speaking leaves the audio engine running but no recognition task.
    private func resumeListeningIfNeeded(force: Bool = false) {
        guard !pilotActive, consentPrompt == nil else { return }
        guard settings.alwaysListen && micReady else {
            if voice.isRunning { voice.stop() }
            phase = .sleeping
            return
        }
        if !voice.isRunning {
            voice.start()
        } else if voice.mode == .busy || voice.mode == .off || (force && voice.mode == .speaking) {
            voice.resume()
        }
        phase = (voice.mode == .wake || voice.mode == .command) ? .listening : .sleeping
    }

    // MARK: input
    /// Called by "Talk to Jarvis" (Siri, Action button, Vocal Shortcuts) and the talk button.
    func listenNow(greet: Bool = true) {
        guard !pilotActive else { return }
        turn += 1
        let listenTurn = turn
        current?.cancel()
        resolveConsent(false)
        discardPendingAction()
        voice.stopSpeaking()
        voice.pauseListening()
        promptedOnce = true
        let go = { [weak self] in
            guard let self = self, self.turn == listenTurn else { return }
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
        guard !pilotActive else { return }
        promptedOnce = false
        addLog("you", text)
        let photo = takePendingPhoto()
        if takeGreeting() {
            // The command comes right after the tea line; the agenda is skipped.
            speakTea { [weak self] in self?.run(text, speak: true, image: photo) }
        } else {
            run(text, speak: true, image: photo)
        }
    }

    /// True once per "Alfred" wake, when the greeting is still allowed.
    private func takeGreeting() -> Bool {
        let g = greetNext
        greetNext = false
        return g && settings.teaGreeting && !pilotActive
    }

    /// Says the tea line at once (cloud voices play it from the cache), then runs `next` unless the turn was replaced.
    private func speakTea(then next: @escaping () -> Void) {
        turn += 1
        let t = turn
        addLog(settings.name, AgendaBrief.teaGreeting)
        phase = .speaking
        voice.speak(AgendaBrief.teaGreeting, cached: true) { [weak self] in
            guard let self = self, self.turn == t else { return }
            next()
        }
    }

    /// Offers today's agenda. Calendar and Reminders are read on-device only after a fresh approval.
    private func giveAgenda() {
        let t = turn
        phase = .thinking
        Task { [weak self] in
            guard let self = self, self.turn == t else { return }
            let allowed = await self.requestConsent(
                title: "Shall I read today's agenda?",
                message: "Alfred will read Calendar events for the next 24 hours and reminders due today from this iPhone, then speak a short briefing. The agenda is composed locally and is not sent to your AI provider.",
                approveTitle: "Read my agenda",
                phase: .reading
            )
            guard self.turn == t else { return }
            guard allowed else {
                ActionLogStore.shared.record(tool: "list_events", outcome: .declined, code: "consent_denied")
                ActionLogStore.shared.record(tool: "list_reminders", outcome: .declined, code: "consent_denied")
                self.addLog(self.settings.name, "Of course, master. I'll leave your diary private for now.")
                self.phase = .speaking
                self.voice.speak("Of course, master. I'll leave your diary private for now.") { [weak self] in
                    guard let self = self, self.turn == t else { return }
                    self.phase = .listening
                    self.voice.listenForCommand(timeout: 6)
                }
                return
            }

            let text = await CalendarService.agenda()
            guard self.turn == t else { return }
            let unavailable = text == AgendaBrief.noAccess
            ActionLogStore.shared.record(tool: "list_events", outcome: unavailable ? .failed : .done, code: unavailable ? "no_access" : "ok")
            ActionLogStore.shared.record(tool: "list_reminders", outcome: unavailable ? .failed : .done, code: unavailable ? "no_access" : "ok")
            self.addLog(self.settings.name, text)
            self.phase = .speaking
            self.voice.speak(text) { [weak self] in
                guard let self = self, self.turn == t else { return }
                self.phase = .listening
                self.voice.listenForCommand(timeout: 6)
            }
        }
    }

    /// Wake word with nothing after it: answer once, then go back to standing by.
    private func heardNothing() {
        guard !pilotActive else { return }
        if takeGreeting() {
            promptedOnce = true  // a second silence ends the turn instead of asking again
            speakTea { [weak self] in self?.giveAgenda() }
            return
        }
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
        let pending = takePendingPhoto()   // a picked photo goes with this question or is dropped, never with a later one
        let img = image?.jpegBase64().map { ImageInput(mime: "image/jpeg", base64: $0) } ?? pending
        run(t, speak: speak, image: img)
    }

    /// Hands over the picked photo once, through the same downscale as the screen path, and forgets it.
    private func takePendingPhoto() -> ImageInput? {
        guard let photo = pendingPhoto else { return nil }
        pendingPhoto = nil
        return photo.jpegBase64().map { ImageInput(mime: "image/jpeg", base64: $0) }
    }

    func run(_ text: String, speak: Bool, image: ImageInput? = nil) {
        turn += 1
        let runTurn = turn
        current?.cancel()
        resolveConsent(false)
        discardPendingAction()
        if !pilotActive {
            if voice.mode == .speaking { voice.stopSpeaking() }
            voice.pauseListening()
        }
        promptedOnce = false
        phase = .thinking
        current = Task { [weak self] in
            guard let self = self else { return }
            let out = await self.process(text, image: image)
            guard !Task.isCancelled, self.turn == runTurn else { return }
            if !out.text.isEmpty { self.addLog(self.settings.name, out.text) }
            if speak && !out.text.isEmpty { self.respond(out) } else { self.finish(out, spoken: false) }
        }
    }

    func cancelCurrent() {
        turn += 1
        current?.cancel()
        resolveConsent(false)
        discardPendingAction()
        voice.stopSpeaking()
        resumeListeningIfNeeded(force: true)
    }

    /// Drops a prepared action when its originating turn is replaced or stopped.
    private func discardPendingAction() {
        guard let action = pendingAction else { return }
        pendingAction = nil
        ActionLogStore.shared.record(tool: action.tool, outcome: .declined, code: "stopped")
    }

    /// Audio interruptions invalidate the work that was in flight without trying to restart
    /// the microphone while the system owns the audio session.
    func audioInterrupted() {
        guard !pilotActive else { return }
        turn += 1
        current?.cancel()
        resolveConsent(false)
        discardPendingAction()
        phase = .sleeping
    }

    func audioInterruptionEnded() {
        guard !pilotActive, UIApplication.shared.applicationState == .active,
              consentPrompt == nil else { return }
        resumeListeningIfNeeded()
    }

    // MARK: the screen pilot
    /// A pilot run starts: end any turn and keep the app alive in the background with silent audio. A wake-word
    /// microphone already running stays on; the pilotActive guards ignore it, so neither side's speech replaces the other's.
    func pilotBegan() {
        pilotActive = true
        turn += 1
        current?.cancel()
        resolveConsent(false)
        discardPendingAction()
        promptedOnce = false
        voice.beginKeepAlive()
        phase = .sleeping
    }

    /// The run ended: listen again the way the app does on returning to the foreground.
    func pilotEnded() {
        guard pilotActive else { return }
        pilotActive = false
        voice.endKeepAlive()
        phase = .sleeping
        // From the background iOS may ignore UIApplication.open, so keep any pending action for the next return to the app.
        if UIApplication.shared.applicationState == .active { appBecameActive() }
    }

    /// Answers without opening the app (used by the "Ask Alfred" shortcut action).
    /// This is still a new turn: it must supersede a live microphone turn and its approvals.
    func answer(_ text: String, speak: Bool) async -> String {
        turn += 1
        let answerTurn = turn
        current?.cancel()
        resolveConsent(false)
        discardPendingAction()
        if !pilotActive {
            if voice.mode == .speaking { voice.stopSpeaking() }
            voice.pauseListening()
        }
        addLog("you", text)
        let out = await process(text, image: nil)
        guard !Task.isCancelled, turn == answerTurn else { return "Stopped." }
        addLog(settings.name, out.text)
        if let a = out.actions.first {
            perform(a)
        } else if speak && !pilotActive {
            let spoken = Agent.speakable(out.text)
            voice.speak(spoken) { [weak self] in
                guard let self, self.turn == answerTurn else { return }
                self.resumeListeningIfNeeded(force: true)
            }
        } else if UIApplication.shared.applicationState == .active {
            resumeListeningIfNeeded(force: true)
        }
        return Agent.speakable(out.text)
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
            return AgentOutcome(text: (error as? JarvisError)?.message ?? "My apologies, master; something went wrong: \(error.localizedDescription)", actions: [])
        }
    }

    // MARK: output
    private func respond(_ out: AgentOutcome) {
        let responseTurn = turn
        let spoken = Agent.speakable(out.text)
        guard !pilotActive else { finish(out, spoken: false); return }
        guard !spoken.isEmpty else { finish(out, spoken: true); return }
        phase = .speaking
        voice.speak(String(spoken.prefix(1500))) { [weak self] in
            guard let self, self.turn == responseTurn else { return }
            self.finish(out, spoken: true)
        }
    }

    private func finish(_ out: AgentOutcome, spoken: Bool) {
        if pilotActive {
            if let action = out.actions.first { perform(action) }
            return
        }
        if let action = out.actions.first {
            phase = .preparing
            perform(action)
            return
        }
        let asked = out.text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
        if spoken && settings.followUp && asked {
            promptedOnce = true
            phase = .listening
            voice.listenForCommand(timeout: 6)
        } else {
            // The recognizer may have been stopped by speech or an interrupted turn even while
            // the audio engine still reports running. Re-arm it from its actual mode.
            resumeListeningIfNeeded(force: true)
        }
    }

    /// Presents a native, explicit approval before any queued action is executed.
    /// If the app is backgrounded, retain the action until the owner returns.
    func perform(_ a: PendingAction) {
        if UIApplication.shared.applicationState == .active {
            phase = .preparing
            open(a)
        } else {
            pendingAction = a
            phase = .preparing
            let name = settings.name
            Task {
                // Never put recipients, message bodies, call details, or destinations in notification payloads.
                await Notify.schedule(
                    title: "\(name): action waiting",
                    body: "Open Alfred to review a prepared action. Nothing has been sent or run.",
                    at: Date().addingTimeInterval(1),
                    info: ["action": "review_pending"]
                )
            }
        }
    }

    /// Every queued action requires an explicit in-app approval. Actions derived from outside
    /// content or reconstructed after a restart also require device-owner authentication.
    private func open(_ a: PendingAction) {
        guard UIApplication.shared.applicationState == .active else {
            pendingAction = a
            ActionLogStore.shared.record(tool: a.tool, outcome: .waited, code: "needs_approval")
            return
        }
        let actionTurn = turn
        Task {
            let approved = await requestConsent(
                title: "Approve this action?",
                message: a.approvalMessage,
                approveTitle: "Approve & open",
                phase: .approving
            )
            guard self.turn == actionTurn else {
                ActionLogStore.shared.record(tool: a.tool, outcome: .declined, code: "stopped")
                return
            }
            guard approved else {
                ActionLogStore.shared.record(tool: a.tool, outcome: .declined, code: "consent_denied")
                addLog(settings.name, ActionGate.declined)
                if !pilotActive {
                    phase = .speaking
                    voice.speak(ActionGate.declined) {
                        guard self.turn == actionTurn else { return }
                        self.resumeListeningIfNeeded()
                    }
                } else {
                    phase = .sleeping
                }
                return
            }

            if ActionGate.needsOwner(a.origin) {
                phase = .approving
                let reason = ActionGate.reason(assistant: settings.name, label: a.label)
                let confirmed = await ownerConfirms(reason)
                guard self.turn == actionTurn else {
                    ActionLogStore.shared.record(tool: a.tool, outcome: .declined, code: "stopped")
                    return
                }
                guard confirmed else {
                    ActionLogStore.shared.record(tool: a.tool, outcome: .declined, code: "not_confirmed")
                    addLog(settings.name, ActionGate.declined)
                    if !pilotActive {
                        phase = .speaking
                        voice.speak(ActionGate.declined) {
                            guard self.turn == actionTurn else { return }
                            self.resumeListeningIfNeeded()
                        }
                    } else {
                        phase = .sleeping
                    }
                    return
                }
            }

            guard self.turn == actionTurn else {
                ActionLogStore.shared.record(tool: a.tool, outcome: .declined, code: "stopped")
                return
            }
            if UIApplication.shared.applicationState != .active {
                perform(a) // Re-queue and ask again when Alfred is in front.
                return
            }
            phase = .executing
            openAndLog(a)
        }
    }

    /// Shows an approval dialog and suspends the tool until the owner makes a choice.
    /// A missing UI, a backgrounded app, a second request, or cancellation fails closed.
    func requestConsent(title: String, message: String, approveTitle: String = "Allow", phase promptPhase: Phase = .reading) async -> Bool {
        guard UIApplication.shared.applicationState == .active,
              !pilotActive, !pilotOpen,
              consentContinuation == nil,
              consentPrompt == nil else { return false }

        let requestID = UUID()
        let previousPhase = phase
        phase = promptPhase
        consentPrompt = ConsentPrompt(id: requestID, title: title, message: message, approveTitle: approveTitle)

        let approved = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    consentPrompt = nil
                    continuation.resume(returning: false)
                    return
                }
                consentRequestID = requestID
                consentContinuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resolveConsent(false, requestID: requestID)
            }
        }

        if consentRequestID == requestID {
            consentRequestID = nil
            consentContinuation = nil
        }
        if phase == promptPhase { phase = previousPhase }
        return approved
    }

    /// Resolves only the prompt identified by its request ID; stale UI/cancellation callbacks
    /// cannot dismiss a newer approval request. A nil ID is reserved for app-background fail-closed.
    func resolveConsent(_ approved: Bool, requestID: UUID? = nil) {
        if let requestID,
           consentRequestID != requestID,
           consentPrompt?.id != requestID { return }

        let continuation = (requestID == nil || consentRequestID == requestID) ? consentContinuation : nil
        if requestID == nil || consentRequestID == requestID {
            consentContinuation = nil
            consentRequestID = nil
        }
        if requestID == nil || consentPrompt?.id == requestID {
            consentPrompt = nil
        }
        continuation?.resume(returning: approved)
    }

    /// Opens the action and logs how it ended: one line per queued action.
    private func openAndLog(_ a: PendingAction) {
        let tool = a.tool
        // These destinations open a composer, call confirmation, search results, or a route;
        // Alfred has not sent the message, completed the call, started playback, or begun navigation.
        let leavesFinalStepToOwner = ["send_message", "send_email", "call", "directions", "play_music"].contains(tool)
        UIApplication.shared.open(a.url, options: [:]) { [weak self] ok in
            let outcome: ActionOutcome = !ok ? .failed : (leavesFinalStepToOwner ? .opened : .done)
            let code = !ok ? "open_failed" : (leavesFinalStepToOwner ? "opened_for_review" : "ok")
            ActionLogStore.shared.record(tool: tool, outcome: outcome, code: code)
            Task { @MainActor in
                guard let self else { return }
                self.phase = .sleeping
                if UIApplication.shared.applicationState == .active {
                    self.resumeListeningIfNeeded()
                }
            }
        }
    }

    /// The device owner authenticates (Face ID, passcode fallback). False if unavailable, declined or failed.
    /// Also used to unlock the action log.
    func ownerConfirms(_ reason: String) async -> Bool {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    func handleNotification(_ info: [String: String]) {
        if let u = info["url"], let url = URL(string: u) {
            // Only the action still waiting here keeps its mark; one rebuilt from the notification is unmarked and asks.
            let a = pendingAction.flatMap { $0.url == url ? $0 : nil } ?? PendingAction(url: url, label: info["label"] ?? "")
            pendingAction = nil
            open(a)
        }
        if info["briefing"] != nil || info["brief"] == "morning", UserDefaults.standard.string(forKey: "lastBriefing") != todayKey { runBriefing() }
        if info["action"] == "arrival_brief", !pilotActive { giveAgenda() }
        if let job = info["job"] { addLog("system", job) }
    }

    func addLog(_ who: String, _ text: String) {
        log.append(LogLine(who: who, text: text))
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }

    // MARK: routines
    func scheduleBriefing() async {
        if settings.briefingOn {
            await Notify.requestPermission()
            await Notify.daily(hour: settings.briefingHour, minute: settings.briefingMinute, id: "briefing", title: "Good morning, master",
                               body: "Your tea and today's agenda await.", info: ["briefing": "1", "brief": "morning"])
        } else {
            Notify.cancel("briefing")
        }
    }

    private var todayKey: String { Date().formatted(.iso8601.year().month().day()) }

    private func briefingIfDue() {
        let now = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let minutes = (now.hour ?? 0) * 60 + (now.minute ?? 0)
        guard settings.briefingOn, UserDefaults.standard.string(forKey: "lastBriefing") != todayKey,
              minutes >= settings.briefingHour * 60 + settings.briefingMinute, minutes < 12 * 60 else { return }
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
