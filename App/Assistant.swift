import Foundation
import SwiftUI
import UIKit
import Speech
import AVFoundation
import LocalAuthentication
import UserNotifications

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
    var choice: ConsentChoice? = nil
    /// The question as he asks it aloud.
    var spoken = ""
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

    @Published var phase: Phase = .sleeping { didSet { LockButler.shared.refresh() } }
    @Published var log: [LogLine] = []
    @Published var jobs: [BackgroundJob] = []
    @Published var pendingAction: PendingAction? { didSet { if pendingAction == nil && oldValue != nil { Self.clearWaitingNotification() } } }
    /// A sheet that goes away unanswered counts as a no, so nothing waits for it for ever.
    @Published var consentPrompt: ConsentPrompt? { didSet { if consentPrompt == nil && consentContinuation != nil { resolveConsent(false) }; LockButler.shared.refresh() } }
    @Published var micReady = false
    /// A goal for the screen pilot; the HUD opens PilotView prefilled with it, then clears it.
    @Published var pilotRequest: PilotRequest?
    /// Goes up when something started on another tab, so Alfred's own comes to the front.
    @Published var homeAsked = 0
    /// A photo the owner picked for the next question. Memory only; it is used once, then dropped.
    @Published var pendingPhoto: UIImage?
    /// Goes up when the owner asks to share; the Screen button then opens iOS's sheet itself.
    @Published private(set) var sharingSheet = 0
    /// The problem note was asked for; while it is up, no question can be shown over it.
    @Published var problemNoteAsked = false
    var problemNoteOpen = false
    /// The same for the camera, the photo picker and "Erase everything".
    var otherSheetOpen = false
    /// Whether the pilot sheet is open (the HUD keeps it current).
    var pilotOpen = false
    /// The pilot that waits or runs, so a spoken "stop" reaches it.
    weak var pilot: PilotController?
    /// A run started aloud from another app: no sheet owns it, so it is held here until it is over.
    private(set) var roamingPilot: PilotController?
    /// True while a pilot run owns the shared voice: wake words and spoken turns wait until it ends.
    private(set) var pilotActive = false

    let voice = VoiceEngine()
    let focusShield = FocusShieldController()
    let settings = Settings.shared
    /// The questions at work and waiting; the rule is written there.
    let line = QuestionLine()
    /// Asks the AI. Tests put a slow one in its place.
    var think: (String, ImageInput?, ToolSession) async throws -> AgentOutcome = { try await Agent.run($0, image: $1, session: $2) }
    /// What the request at work has done, and the same for the last one that was stopped.
    private var working: DoneActs?
    private var stopped: DoneActs?
    private var pendingFocusShieldDigest: String?
    private var erasures = 0
    /// For "Erase everything": a question still ending then saves nothing afterwards.
    func forgetWhatWasDone() { stopped = nil; erasures += 1 }
    /// Times Stop was pressed or said: an action on its way to opening checks it.
    private var stops = 0
    private var openedAt = Date.distantPast
    private var consentContinuation: CheckedContinuation<Bool, Never>?
    private var consentRequestID: UUID?
    /// The question in the line that opened the sheet; nil for a task's, the agenda's or an action's.
    private var sheetAsker: Int?
    /// From the question on a sheet until its asker goes on.
    private var asking = false
    /// A turn ended while a sheet was up: what standDown() does is still owed.
    private var endedUnderSheet = false
    /// Tools at work now, a background task's too.
    private var acting = 0
    private(set) var booted = false
    private var promptedOnce = false
    /// "Alfred" woke us and the tea greeting is due before the next spoken turn.
    private var greetNext = false
    /// Bumped whenever a turn is cancelled or replaced, so a finished greeting doesn't resume a stale one.
    private(set) var turn = 0
    /// The phone action of the reply being spoken now; `finish` handles it when the speech ends.
    var speakingAction: PendingAction?
    /// Whether any action has waited since launch: if none has, a tapped "action waiting" is from before iOS closed the app.
    private var actionKept = false
    /// The arrival brief's agenda, kept until it can be asked about.
    private var agendaPending = false
    /// The day a briefing was held back because the iPhone was locked.
    private var briefingHeld: String?
    /// Trips to the background so far: a refusal that spans one was nobody's choice.
    private(set) var backgroundCount = 0
    /// The prompt Alfred has asked aloud: what is heard next answers it.
    private var voiceAnswer: (id: UUID, spokenYes: Bool, again: Bool)?
    /// The prompt asked aloud from another app: with nobody at the sheet, anything but a clear yes is a no.
    private var aloudOnlyID: UUID?
    /// How long such a question may stay open.
    static let aloudLimit: TimeInterval = 45

    init() {
        Backup.finishInterrupted()   // before anything reads the files
        _ = MemoryStore.shared   // marks older text with today's service before another can be chosen
        Protect.apply()
        OfflineTimers.prune()
        Task { Forgetting.expire() }   // later: deleting reaches Assistant.shared, which is still being made here
        voice.onWake = { [weak self] in
            guard let self = self, self.consentPrompt == nil else { return }   // an open sheet keeps its phase
            // Never greet over speech (phase is still .speaking then) or during a pilot run.
            self.shareNext = !self.pilotActive && self.voice.wakeWord == "alfred"
            self.greetNext = self.settings.teaGreeting && !self.pilotActive && self.phase != .speaking && self.voice.wakeWord == "alfred"
            self.phase = .heard
        }
        voice.onCommand = { [weak self] text in self?.heardCommand(text) }
        voice.onSilence = { [weak self] in self?.heardNothing() }
        focusShield.onAutomaticStandDown = { [weak self] digest in
            self?.receiveFocusShieldDigest(digest)
        }
    }

    func boot() {
        guard !booted else { return }
        booted = true
        HandLink.takeKey()
        _ = FirstStart.shared   // decides before anything new is written whether this is a first start
        _ = LocationService.shared
        _ = NetMonitor.shared
        CustomAgents.ensureDefaults()
        Task { await Self.removeOldActionNotifications() }
        if !FirstStart.shared.waiting { startUp(asking: true, access: FirstStart.shared.access) }
    }

    func appBecameActive() {
        Forgetting.expire()
        LockButler.shared.appBecameActive()
        focusShield.appBecameActive()
        // A run started from another app gets its sheet: the log, the confirmations and Stop are there.
        if let run = roamingPilot, !pilotOpen {
            homeAsked += 1
            pilotRequest = PilotRequest(goal: run.goal, adopted: run)
            return
        }
        guard !pilotActive else { return }   // pilotEnded() runs these once the run is over
        // Do not restart listening or begin a briefing while something is waiting for, or asking, the owner.
        if !runWaiting() && consentPrompt == nil && phase != .approving {
            if settings.alwaysListen && micReady && !voice.isRunning {
                voice.start()
                phase = .listening
            }
            if !ownerTalks && pendingAction == nil { briefingIfDue() }   // runWaiting() is also false while either holds
        }
        Task { await ButlerReminders.refreshSigningReminder() }
        OfflineBrain.shared.connectionChanged()
        deliverPendingFocusShieldDigest()
    }

    /// Only a real trip to the background ends a prompt; Control Center or Face ID (.inactive) leaves it up.
    func appEnteredBackground() {
        backgroundCount += 1
        resolveConsent(false)
        // He finishes his answer when the screen goes dark or another app comes up. Only where Alfred himself has just
        // opened Maps or Messages does the next question go on in writing.
        if Date().timeIntervalSince(openedAt) < 5 { line.silence() }
    }

    /// A call, Siri or headphones pulled out: speech and work end, and neither starts again by itself.
    /// A question whose sheet is up stays for a tap, and is then answered in writing.
    func cutShort() {
        guard !pilotActive else { return }
        keepSpeakingAction()
        let sheet = consentPrompt != nil
        if sheet, let id = sheetAsker, line.holds(id) { line.silence(); return }
        guard !line.isIdle || voice.mode == .speaking || phase == .thinking else { return }
        turn += 1
        endQuestions("Cut short. Please ask me again, master.")
        // A task's sheet stays for a tap, with its own phase; a question being asked aloud is voiceInterrupted()'s.
        if sheet {
            if voice.mode == .speaking && voiceAnswer == nil { voice.hush(); voice.resume() }
            return
        }
        if voice.mode == .speaking { voice.hush() }
        if voice.mode == .busy { voice.resume() }
        if voice.mode != .command { phase = settings.alwaysListen && voice.isRunning ? .listening : .sleeping }
    }

    private func endQuestions(_ why: String) {
        if let working { stopped = working }
        working = nil
        let n = line.endAll()
        if n > 0 { addLog("system", n == 1 ? why : "\(why) \(n) questions were not answered.") }
    }

    /// Waits until the owner has finished talking and no sheet is up; with `speechToo`, also for Alfred's last words and
    /// for the action being opened (not for a background task's tool, which may itself wait for the line). False if the question was ended meanwhile.
    private func quiet(speechToo: Bool = true) async -> Bool {
        while !Task.isCancelled, voice.mode == .command || consentPrompt != nil
                || (speechToo && (voice.mode == .speaking || [.preparing, .approving].contains(phase) || (phase == .executing && acting == 0))) {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return !Task.isCancelled
    }

    /// Siri, a notification or a cold launch can arrive just before the app is active: waits up to about 3 s.
    func waitUntilActive() async -> Bool {
        for _ in 0..<30 {
            if UIApplication.shared.applicationState == .active { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return UIApplication.shared.applicationState == .active
    }

    /// Whether a new prompt could be shown right now.
    private var canAsk: Bool {
        !DeviceLock.isLocked && UIApplication.shared.applicationState == .active && !pilotActive && consentContinuation == nil && consentPrompt == nil && !problemNoteOpen && !otherSheetOpen
    }

    /// Whether a question can be asked by voice alone, from another app.
    var canAskAloud: Bool {
        AppAway.isAway && !DeviceLock.isLocked && consentContinuation == nil && consentPrompt == nil && !problemNoteOpen && !otherSheetOpen
            && !pilotOpen && !pilotActive && roamingPilot == nil && pilot?.waiting != true && voice.mode == .busy
    }

    /// Whether `requestConsent` would show its sheet now.
    var canShowPrompt: Bool { canAsk && !pilotOpen }

    /// Whether a background task has to wait before it asks: the owner talks or is being answered, or another sheet is up
    /// or on its way. Not while executing or approving: that may be the task itself.
    var taskMustWait: Bool {
        !line.isIdle || [.command, .speaking].contains(voice.mode) || asking || consentPrompt != nil || phase == .preparing || problemNoteOpen || otherSheetOpen
    }

    func beginAction() {
        acting += 1
        phase = .executing
    }
    /// `before`: the phase when it began.
    func endAction(_ before: Phase) {
        acting -= 1
        if phase == .executing && acting == 0 { phase = settled(before) }
    }

    /// What the phase may go back to after a sheet or an action: never to work that has ended meanwhile, as nobody would
    /// end it again.
    func settled(_ p: Phase) -> Phase {
        guard [.preparing, .approving, .executing].contains(p) else { return p }
        if acting > 0 { return .executing }
        if !line.isIdle { return .thinking }
        return !pilotActive && voice.isRunning && (settings.alwaysListen || voice.mode == .command) ? .listening : .sleeping
    }

    /// Whatever waited for the camera, the photo picker or "Erase everything" to close can be shown now.
    func otherSheetClosed() {
        otherSheetOpen = false
        runWaiting()
    }

    /// The owner is being listened to, or is hearing the "Yes?" before it.
    private var ownerTalks: Bool { voice.mode == .command || (promptedOnce && voice.mode == .speaking) }

    /// Presents what was kept for a better moment, the action first. True if something started.
    @discardableResult
    func runWaiting(agenda: Bool = true) -> Bool {
        guard !ownerTalks, line.isIdle else { return false }   // the end of that turn comes back here
        if let a = pendingAction, canAsk, a.preapproved || !pilotOpen {
            pendingAction = nil
            open(a)
            return true
        }
        if agenda && agendaPending && canAsk && !pilotOpen {
            agendaPending = false
            giveAgenda()
            return true
        }
        if briefingHeld == todayKey && canAsk && !pilotOpen {
            runBriefing()
            return true
        }
        return false
    }

    /// The way out of an action or a turn: run what waits, else listen again or stand by.
    private func standDown(agenda: Bool = true) {
        endedUnderSheet = consentPrompt != nil   // requestConsent() makes up for it
        guard !endedUnderSheet, !runWaiting(agenda: agenda) else { return }
        if !pilotActive {
            if voice.mode == .busy {
                voice.resume()
            } else if settings.alwaysListen && micReady && !voice.isRunning {
                voice.start()
            }
        }
        guard line.isIdle else { phase = .thinking; return }
        shareAtName()   // after a request, never before it: an approval could not be shown under iOS's sheet
        phase = !pilotActive && voice.isRunning && (settings.alwaysListen || voice.mode == .command) ? .listening : .sleeping
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.deliverPendingFocusShieldDigest()
        }
    }

    /// The expiry digest is kept until Alfred is in front, unlocked and between turns.
    private func receiveFocusShieldDigest(_ digest: String) {
        pendingFocusShieldDigest = digest
        addLog(settings.name, digest)
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.deliverPendingFocusShieldDigest()
        }
    }

    /// Called when the app returns or protected data becomes available.
    func focusShieldAccessChanged() {
        if let unlockedDigest = focusShield.releasePendingDigest() {
            pendingFocusShieldDigest = unlockedDigest
            addLog(settings.name, unlockedDigest)
        }
        deliverPendingFocusShieldDigest()
    }

    private func deliverPendingFocusShieldDigest() {
        guard let digest = pendingFocusShieldDigest,
              UIApplication.shared.applicationState == .active,
              !DeviceLock.isLocked,
              !pilotActive, !pilotOpen,
              consentPrompt == nil, !problemNoteOpen, !otherSheetOpen,
              line.isIdle,
              voice.mode != .command, voice.mode != .speaking,
              phase == .sleeping || phase == .listening else { return }

        pendingFocusShieldDigest = nil
        phase = .speaking
        voice.speak(digest, priority: .urgent) { [weak self] in self?.standDown() }
    }

    // MARK: input
    /// Called by "Talk to Jarvis" (Siri, Action button, Vocal Shortcuts) and the talk button.
    func listenNow(greet: Bool = true) {
        guard !pilotActive, !FirstStart.shared.waiting else { return }   // Siri or the Action button during the guide
        keepSpeakingAction()
        turn += 1
        let t = turn
        voiceAnswer = nil
        voice.hush()
        endQuestions("Stopped.")
        endedUnderSheet = false
        promptedOnce = true
        goalAsked = nil
        let go = { [weak self] in
            guard let self = self, self.turn == t else { return }
            self.phase = .listening
            self.voice.listenForCommand()
        }
        guard micReady else {
            phase = .sleeping   // nothing is at work while iPhone asks
            VoiceEngine.requestPermissions { [weak self] ok in
                guard let self = self else { return }
                self.micReady = ok
                if ok { go() } else if self.turn == t { self.standDown() }
            }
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
        if pilotActive { heardDuringPilot(text); return }
        // Ahead of a sheet's yes or no: "stop" ends the waiting questions too.
        if stopNow(text) { greetNext = false; promptedOnce = false; goalAsked = nil; shareNext = false; return }
        if let ask = voiceAnswer { heardAnswer(text, ask); return }
        if let prompt = consentPrompt { heardOverSheet(text, prompt.id); return }
        if Self.isOnlyName(text) { heardNothing(); return }
        promptedOnce = false
        addLog("you", text)
        let words = Self.nameless(text), asked = goalAsked
        goalAsked = nil
        if words.contains("shar") || words.contains("screen") { shareNext = false }   // the request itself sees to it

        if !OfflineBrain.shared.awaitsAnswer, let command = FocusShieldCommand.parse(text) {
            greetNext = false
            shareNext = false
            switch command {
            case .engage(let minutes):
                switch focusShield.activate(minutes: minutes) {
                case .started:
                    let duration = minutes ?? FocusShieldState.defaultDurationMinutes
                    return answer("Shield raised for \(duration) minutes, master. Only urgent matters get past the door.")
                case .alreadyActive(let remaining):
                    return answer("Shield is already up, master — \(remaining) minutes remaining.")
                }
            case .status:
                return answer(focusShield.statusLine())
            case .note(let note):
                switch focusShield.queueNote(note) {
                case .queued:
                    return answer("Held for later, master. Back to work.")
                case .inactive:
                    return answer("The shield is down, master. I haven't held that note.")
                case .full:
                    return answer("Digest queue is full, master. All 50 notes are being kept.")
                case .dropped:
                    return answer("I couldn't keep that note, master. The digest is full.")
                }
            case .standDown:
                return answer(focusShield.standDown() ?? "The shield is already down, master.")
            case .badDuration:
                return answer("Give me a duration between 1 and 240 minutes, master.")
            }
        }

        if let asked, Date().timeIntervalSince(asked) < 30 {
            if PilotWords.declines(words) { return answer("Very good, master.") }
            (greetNext, shareNext) = (false, false)
            return pilotByWord(PilotWords.goal(words) ?? words)
        }
        if let goal = PilotWords.goal(words) {
            (greetNext, shareNext) = (false, false)
            return pilotByWord(goal)
        }
        let photo = takePendingPhoto()
        greetNext = false   // the tea line belongs to the name alone
        run(text, speak: true, image: photo, aloud: true)
    }

    /// When he asked what to pilot: the next words are the answer. A new "Alfred" starts afresh.
    private var goalAsked: Date?
    var waitsForGoal: Bool { goalAsked != nil }
    func askForGoal() {
        let t = turn
        phase = .speaking
        voice.speak("What shall I do here, master?") { [weak self] in
            guard let self, self.turn == t else { return }
            self.goalAsked = Date()
            self.phase = .listening
            self.voice.listenForCommand()
        }
    }

    /// One line in reply to a spoken command, then he waits for his name again.
    func answer(_ line: String) {
        let t = turn
        addLog(settings.name, line)
        phase = .speaking
        voice.speak(line) { [weak self] in
            guard let self, self.turn == t else { return }
            self.standDown()
        }
    }

    /// While the pilot runs, Alfred obeys one kind of word: stop.
    private func heardDuringPilot(_ text: String) {
        let t = Self.nameless(text)
        if Self.stopsPilot(t) {
            pilot?.stop()   // "stop the screen pilot" names a screen, but not the share
        } else if Self.meansStop(t) || t.hasPrefix("stop ") {
            if t.contains("shar") || t.contains("screen") { stopSharing() } else { pilot?.stop() }
        }
        phase = .sleeping
        voice.resume()
    }

    /// Set by "Alfred" until the sheet had its chance.
    private var shareNext = false

    /// Opens iOS's sharing sheet once per "Alfred". No app may start the sharing itself, or open the sheet from behind another app.
    private func shareAtName() {
        guard shareNext, consentPrompt == nil else { return }
        shareNext = false
        let state = SharedScreen.state
        guard settings.shareOnName, !AppAway.isAway, !DeviceLock.isLocked, !pilotActive, !pilotOpen, !state.isRunning, !state.isImpossible else { return }
        shareScreen()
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

    /// The owner's "always ask" setting; anything else is "smart".
    private var alwaysAsks: Bool { settings.approvalMode != "smart" }

    /// Today's agenda, at an arrival notification. That is the owner's own tap, so
    /// smart mode reads it at once, but never on a locked iPhone. It is composed on-device either way.
    private func giveAgenda() {
        guard consentContinuation == nil, consentPrompt == nil, line.isIdle else { agendaPending = true; return }
        keepSpeakingAction()
        turn += 1
        voice.stopSpeaking()
        let t = turn
        let backgrounds = backgroundCount
        phase = .thinking
        Task { [weak self] in
            guard let self = self, self.turn == t else { return }
            if self.alwaysAsks {
                let active = await self.waitUntilActive()
                guard self.turn == t else { return }
                guard active, self.canAsk, !self.pilotOpen else { self.agendaWaits(); return }
                let allowed = await self.requestConsent(
                    title: "Shall I read today's agenda?",
                    message: "Alfred will read Calendar events for the next 24 hours and reminders due today from this iPhone, then speak a short briefing. " + Words.staysHere("The agenda is composed locally and is not sent to your AI provider."),
                    approveTitle: "Read my agenda",
                    phase: .reading,
                    spokenYes: true,
                    endsTurn: true
                )
                guard self.turn == t else { return }
                guard allowed else {
                    let left = await self.leftScreen(since: backgrounds)
                    guard self.turn == t else { return }
                    if left { self.agendaWaits(); return }
                    ActionLogStore.shared.record(tool: "list_events", outcome: .declined, code: "consent_denied")
                    ActionLogStore.shared.record(tool: "list_reminders", outcome: .declined, code: "consent_denied")
                    self.addLog(self.settings.name, "Of course, master. I'll leave your diary private for now.")
                    self.phase = .speaking
                    self.voice.speak("Of course, master. I'll leave your diary private for now.") { [weak self] in
                        guard let self = self, self.turn == t else { return }
                        self.afterAgenda()
                    }
                    return
                }
            }

            if DeviceLock.isLocked { self.agendaWaits(); return }
            let text = await CalendarService.agenda()
            guard self.turn == t else { return }
            let unavailable = text == AgendaBrief.noAccess
            ActionLogStore.shared.record(tool: "list_events", outcome: unavailable ? .failed : .done, code: unavailable ? "no_access" : "ok")
            ActionLogStore.shared.record(tool: "list_reminders", outcome: unavailable ? .failed : .done, code: unavailable ? "no_access" : "ok")
            self.addLog(self.settings.name, text)
            self.phase = .speaking
            self.voice.speak(text) { [weak self] in
                guard let self = self, self.turn == t else { return }
                self.afterAgenda()
            }
        }
    }

    private func agendaWaits() {
        agendaPending = true
        let locked = DeviceLock.isLocked
        guard locked || UIApplication.shared.applicationState != .active else { standDown(); return }
        let line = locked ? "Unlock your iPhone and open Alfred for today's agenda, master." : "Open Alfred and I'll ask about your agenda, master."
        addLog(settings.name, line)
        phase = .speaking
        voice.speak(line) { [weak self] in self?.standDown() }
    }

    private var lastSharing: ShareState?
    /// A Screen button noticed a change (the pilot has one too). Only a share that went wrong is worth a word, once.
    func sharingChanged(to new: ShareState) {
        defer { lastSharing = new }
        if new != lastSharing && (new == .lost || new == .noPicture) { tell(new.line) }
    }

    private var shareWait: Task<Void, Never>?
    /// Opens iOS's sharing sheet; says when the screen can be seen, or why it can't.
    func shareScreen() {
        sharingSheet += 1
        shareWait?.cancel()
        shareWait = Task { @MainActor [weak self] in
            let start = Date()
            while Date().timeIntervalSince(start) < 45 {
                if Task.isCancelled { return }
                if SharedScreen.isLive {
                    self?.tell("I can see your screen, master. Go to the app you mean, then say my name and “look at my screen”. For help step by step, say “pilot” there.")
                    return
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            if !Task.isCancelled {
                self?.tell(SharedScreen.state.line)
            }
        }
    }

    /// Ends the pilot too: without the screen it has nothing to go by.
    func stopSharing() {
        pilot?.stop()
        shareWait?.cancel()
        SharedScreen.stop()
    }

    /// A sentence of the app's own: always shown, and spoken unless something else is going on.
    func tell(_ line: String, priority: FocusShieldPriority = .normal) {
        if !pilotActive, focusShield.hold(line, priority: priority) {
            addLog("system", "Focus Shield held a non-urgent update.")
            return
        }
        addLog(settings.name, line)
        guard !pilotActive, !pilotOpen, consentPrompt == nil, voice.mode != .command, phase == .listening || phase == .sleeping else { return }
        phase = .speaking
        voice.speak(line, priority: priority) { [weak self] in self?.standDown() }
    }

    private func afterAgenda() {
        guard pendingAction == nil, consentPrompt == nil else { standDown(); return }
        voice.listenForCommand(timeout: 6)
        phase = voice.isRunning ? .listening : .sleeping
    }

    /// Wake word with nothing after it: answer once, then go back to standing by.
    private func heardNothing() {
        if pilotActive { heardDuringPilot(""); return }
        if let ask = voiceAnswer { heardAnswer("", ask); return }
        if let prompt = consentPrompt { heardOverSheet("", prompt.id); return }
        if takeGreeting() && line.isIdle {
            promptedOnce = true  // a second silence ends the turn instead of asking again
            shareAtName()
            speakTea { [weak self] in
                self?.phase = .listening
                self?.voice.listenForCommand(timeout: 8)
            }
            return
        }
        if promptedOnce {
            promptedOnce = false
            standDown()
            return
        }
        promptedOnce = true
        phase = .speaking
        let t = turn
        voice.speak(["Yes?", "At your service.", "I'm listening."].randomElement() ?? "Yes?") { [weak self] in
            guard let self = self, self.turn == t else { return }
            self.phase = .listening
            self.voice.listenForCommand(timeout: 6)
        }
    }

    /// Typed requests (and camera/screen questions) from the app.
    func ask(_ text: String, image: UIImage? = nil, speak: Bool = false) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !stopNow(t) else { return }
        addLog("you", t)
        let pending = takePendingPhoto()   // a picked photo goes with this question or is dropped, never with a later one
        let img = image?.jpegBase64().map { ImageInput(mime: "image/jpeg", base64: $0) } ?? pending
        run(t, speak: speak, image: img)
    }

    /// Hands over the picked photo once, through the same downscale as the screen path, and forgets it.
    /// A locked iPhone drops it and says so: anyone could be asking, and it must not ride along with a later question.
    private func takePendingPhoto() -> ImageInput? {
        guard let photo = pendingPhoto else { return nil }
        pendingPhoto = nil
        if DeviceLock.isLocked {
            addLog("system", "Your iPhone is locked, master, so I left your photo out. Pick it again once it's unlocked.")
            return nil
        }
        return photo.jpegBase64().map { ImageInput(mime: "image/jpeg", base64: $0) }
    }

    /// Silence while the AI thinks sounds as if he had not heard. After this many seconds he says so, once per question.
    var patience = 3.0
    /// The question came by voice and an AI answered: the owner may go on talking without saying the name.
    private var talkOn = false

    /// `aloud`: the owner spoke it, so the conversation may go on after the answer.
    func run(_ text: String, speak: Bool, image: ImageInput? = nil, appPrompt: Bool = false, aloud: Bool = false) {
        let first = line.isIdle
        if first { startTurn() } else if voice.mode != .command && [.sleeping, .listening, .heard].contains(phase) { phase = .thinking }
        line.add { [weak self] id in
            guard let self = self else { return }
            if !first {
                guard await self.quiet() else { return }
                self.startTurn()
            }
            var moment = false
            let t = self.turn, wait = self.patience
            let aside = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard let self, !Task.isCancelled, speak, self.turn == t, self.line.speaks(id), [.thinking, .reading].contains(self.phase),
                      self.consentPrompt == nil, !self.pilotActive, ![.command, .speaking].contains(self.voice.mode) else { return }
                moment = true
                self.voice.speak("One moment, master.", cached: true) {}
            }
            let out = await self.process(text, image: image, appPrompt: appPrompt)
            aside.cancel()
            if Task.isCancelled { return }
            if !out.text.isEmpty { self.addLog(self.settings.name, out.text) }
            while moment, self.voice.mode == .speaking, !Task.isCancelled { try? await Task.sleep(nanoseconds: 50_000_000) }
            if Task.isCancelled { return }
            self.talkOn = aloud && out.service != nil
            if speak && !out.text.isEmpty && self.line.speaks(id) {
                // The owner may be asking the next thing, and a sheet's yes or no must not be mixed up with this answer.
                guard await self.quiet(speechToo: false) else { return }
            }
            self.line.done(id)
            if speak && !out.text.isEmpty && self.line.speaks(id) { self.respond(out) } else { self.finish(out, spoken: false) }
        }
    }

    /// A question asked while he speaks ends that speech; its action waits.
    private func startTurn() {
        keepSpeakingAction()
        turn += 1
        if voice.mode == .speaking && !pilotActive { voice.hush() }
        promptedOnce = false
        endedUnderSheet = false   // this turn has an end of its own
        phase = .thinking
    }

    /// "Stop" while he works or speaks goes ahead of every question. True if that is what was said.
    private func stopNow(_ text: String) -> Bool {
        guard !pilotActive, !line.isIdle || voice.mode == .speaking || phase.tapStops, Self.meansStop(Self.nameless(text), atWork: true) else { return false }
        addLog("you", text)
        pilot?.stop()
        // Said to a locked iPhone it may be anyone, so what the owner had waiting stays.
        let locked = DeviceLock.isLocked
        if locked && pendingAction == nil { keepSpeakingAction() }
        cancelCurrent(keepWaiting: locked)
        return true
    }

    /// Stop. `keepWaiting` is for a face tap or the widget, which must not drop what waits.
    func cancelCurrent(keepWaiting: Bool = false) {
        speakingAction = nil
        endedUnderSheet = false
        turn += 1
        stops += 1
        endQuestions("Stopped.")
        resolveConsent(false)
        if !keepWaiting {
            pendingAction = nil
            agendaPending = false
        }
        voice.stopSpeaking()
        phase = settings.alwaysListen ? .listening : .sleeping
        voice.resume()
    }

    // MARK: the screen pilot
    /// Starts a run with no sheet in front, after a spoken yes. False if one is already held.
    @discardableResult
    func startRoaming(goal: String) -> Bool {
        guard roamingPilot == nil else { return false }
        let run = PilotController()
        run.onOver = { [weak self, weak run] in
            if self?.roamingPilot === run { self?.roamingPilot = nil }
        }
        roamingPilot = run
        run.startWhenShared(goal: goal, sharing: true)
        if !run.waiting { roamingPilot = nil }
        return roamingPilot != nil
    }

    /// A run started aloud lets the reply to that request finish first: its start ends every question.
    func mayBegin(_ run: PilotController) -> Bool {
        run !== roamingPilot || (line.isIdle && voice.mode != .speaking)
    }

    /// A pilot run starts: end any turn and keep the app alive in the background with silent audio. A wake-word
    /// microphone already running stays on; the pilotActive guards ignore it, so neither side's speech replaces the other's.
    func pilotBegan() {
        endQuestions("Stopped.")
        pilotActive = true
        promptedOnce = false
        voice.beginKeepAlive()
        phase = .sleeping
    }

    /// The run ended: listen again the way the app does on returning to the foreground.
    func pilotEnded() {
        guard pilotActive else { return }
        pilotActive = false
        roamingPilot = nil   // over: coming back must not open its sheet again
        voice.endKeepAlive()
        if voice.mode == .busy { voice.resume() }   // a microphone that ran all along waits for the name again
        phase = voice.isRunning && settings.alwaysListen ? .listening : .sleeping
        // From the background iOS may ignore UIApplication.open, so keep any pending action for the next return to the app.
        if UIApplication.shared.applicationState == .active { appBecameActive() }
    }

    /// Answers without opening the app (used by the "Ask Jarvis" shortcut action).
    func answer(_ text: String, speak: Bool) async -> String {
        if stopNow(text) { return "Very good." }
        addLog("you", text)
        var spoken = "I was stopped before I could answer that, master."
        let first = line.isIdle
        let task = line.add { [self] id in
            if !first { guard await quiet() else { return } }
            let before = phase
            let out = await process(text, image: nil)
            if Task.isCancelled { return }
            line.done(id)
            // A tool leaves its phase behind; one with a sheet up belongs to another request.
            if [.reading, .preparing, .approving, .executing].contains(phase) && consentPrompt == nil { phase = before }
            addLog(settings.name, out.text)
            if let a = out.actions.first { perform(a) }
            spoken = Agent.speakable(out.text)
            if speak && !pilotActive && line.speaks(id) {
                let t = turn
                voice.speak(spoken) { [weak self] in if self?.turn == t { self?.standDown() } }
            } else if out.actions.isEmpty && line.isIdle && voice.mode != .speaking {
                // A queued question left him thinking; and what waited for the line runs now, or when the sheet closes.
                if phase == .thinking || consentPrompt != nil { standDown() } else if phase == .listening || phase == .sleeping { runWaiting() }
            }
        }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        return spoken
    }

    /// "Stop the pilot", "cancel the screen pilot": `t` as nameless() leaves it.
    static func stopsSharing(_ t: String) -> Bool {
        t.range(of: "^(stop|end|cancel) (the |my )?(screen ?)?(sharing|share)( (the|my|this) screen)?( now)?$", options: .regularExpression) != nil
    }

    static func stopsPilot(_ t: String) -> Bool {
        t.range(of: "^(stop|cancel|end) (the )?(screen )?pilot$", options: .regularExpression) != nil
    }

    private func localCommand(_ text: String) -> String? {
        let t = Self.nameless(text)
        // In a quiz, "how many questions are left" is about the quiz.
        if !Tutor.shared.quizzing || t.range(of: "\\b(today|ai)\\b", options: .regularExpression) != nil,
           let line = UsageToday.shared.answer(to: t) { return line }
        if let stopped, Self.asksWhatWasDone(t) { return stopped.said }
        if Self.stopsPilot(t), let p = pilot, p.waiting || p.running {
            dropOnSpokenWord(); p.stop()
            return "Very good. The pilot has stopped."
        }
        // Must also work when no AI service answers.
        if t == "make a problem note" { return askForProblemNote() }
        if Self.stopsSharing(t) {
            let waited = pilot?.waiting == true, running = SharedScreen.state.isRunning
            if waited { pilot?.stop() }   // it would start as soon as a share began
            if running { stopSharing() }
            ActionLogStore.shared.record(tool: "stop_sharing", outcome: .done, code: "ok")
            return running ? "Sharing is ending, master; iPhone shows a short notice." : "Sharing is already off, master."
        }
        if Self.meansStop(t) { dropOnSpokenWord(); pilot?.stop() }   // as the Stop buttons do
        if pendingAction != nil, Self.spokenAnswer(text) == false || ["stop that", "stop it", "cancel that", "cancel it", "don't do that", "forget it"].contains(t) {
            dropOnSpokenWord()
            return "Very good."
        }
        if Self.meansStop(t) || ["that's all", "thats all", "thanks", "thank you", "goodbye", "bye", "no thanks"].contains(t) {
            return "Very good."
        }
        if ["stop listening", "go to sleep", "sleep mode", "mute"].contains(t) {
            settings.alwaysListen = false
            return "Going quiet. Tap the core, or say Talk to \(settings.name) to Siri, when you need me."
        }
        if let line = UndoStack.shared.tone({ settings.personalityCommand(t) }) { return line }
        if ["start listening", "wake up", "always listen"].contains(t) {
            settings.alwaysListen = true
            voice.start()
            return "Listening for my name again."
        }
        return nil
    }

    /// Said to a locked iPhone it may be anyone, so what the owner had waiting stays.
    private func dropOnSpokenWord() {
        if !DeviceLock.isLocked { pendingAction = nil }
    }

    private func process(_ text: String, image: ImageInput?, appPrompt: Bool = false) async -> AgentOutcome {
        let acts = DoneActs(), erasuresBefore = erasures
        working = acts
        let out = await DoneActs.$current.withValue(acts) { await reply(to: text, image: image, appPrompt: appPrompt) }
        if working === acts { working = nil }
        guard Task.isCancelled else {
            // Anything answered since the Stop is newer than it, with or without an AI service.
            let t = Self.nameless(text)
            if !Self.asksWhatWasDone(t) && !Self.meansStop(t, atWork: true) { stopped = nil }
            return out
        }
        if !acts.isEmpty && erasures == erasuresBefore {
            // The next request has to know, or it would do the same again.
            let store = MemoryStore.shared
            addLog(settings.name, acts.said)
            store.addTurn(text, acts.said, outside: store.sessionTurns().last?.carriesOthersWords == true || acts.sawOthersWords,
                          service: settings.provider, isPrivate: true, memories: true)
        }
        return AgentOutcome(text: "", actions: [])
    }

    private func reply(to text: String, image: ImageInput?, appPrompt: Bool) async -> AgentOutcome {
        Forgetting.expire()
        if !appPrompt, let line = await Forgetting.heard(Self.nameless(text)) { return AgentOutcome(text: line, actions: []) }
        if let kept = OfflineBrain.shared.answerOffer(text) { return AgentOutcome(text: kept, actions: []) }
        if let quick = localCommand(text) { return AgentOutcome(text: quick, actions: []) }
        // Needs no AI service and opens nothing.
        if SelfCheck.isRequest(Self.nameless(text)) { return AgentOutcome(text: SelfCheck.summary(await SelfCheck.current()), actions: []) }
        if !appPrompt, let line = await UndoStack.shared.heard(Self.nameless(text)) { return AgentOutcome(text: line, actions: []) }
        if !appPrompt, let quick = UndoStack.shared.mode({ Tutor.shared.heard(Self.nameless(text)) }) { return AgentOutcome(text: quick, actions: []) }
        if !appPrompt, let done = await Routines.shared.heard(text) { return done }
        if !appPrompt, image == nil, let own = await OfflineBrain.shared.ownTimer(text) { return own }
        do {
            if !DeviceLock.isLocked {   // old chats are summed up at the next question asked unlocked
                await MemoryStore.shared.compact { history in
                    (try? await LLM.quick("Summarize these past exchanges between a user and their assistant in 2-4 sentences of useful long-term context (facts, plans, preferences, open items). Third person, no preamble.\n\n" + history)) ?? ""
                }
            }
            let session = ToolSession()
            session.appPrompt = appPrompt
            let out = try await OfflineBrain.shared.turn(text, photo: image != nil) { try await think(text, image, session) }
            try Task.checkCancellation()
            if out.service != nil { Tutor.shared.answered(out.text) }
            // A line Alfred says without asking any service is no exchange: saved, it would hide what came before it.
            if out.service != nil {
                MemoryStore.shared.addTurn(text, out.text, outside: out.carriesOthersWords, service: out.service, isPrivate: out.isPrivate, memories: out.memories, local: out.local)
            }
            return out
        } catch is CancellationError {
            return AgentOutcome(text: "", actions: [])
        } catch {
            return AgentOutcome(text: (error as? JarvisError)?.message ?? "My apologies, master; something went wrong: \(error.localizedDescription)", actions: [])
        }
    }

    // MARK: output
    private func respond(_ out: AgentOutcome) {
        let spoken = Agent.speakable(out.text)
        guard !pilotActive else { finish(out, spoken: false); return }
        guard !spoken.isEmpty else { finish(out, spoken: true); return }
        phase = .speaking
        let t = turn
        voice.speak(String(spoken.prefix(1500))) { [weak self] in
            guard let self = self, self.turn == t else { return }
            self.speakingAction = nil
            self.finish(out, spoken: true)
        }
        speakingAction = out.actions.first   // after speak(), which keeps the action of a reply it replaces
    }

    /// Something else takes over mid-reply; the reply's action is still wanted, so it waits for the end of the new turn.
    func keepSpeakingAction() {
        guard let a = speakingAction else { return }
        speakingAction = nil
        keep(a)
    }

    private func finish(_ out: AgentOutcome, spoken: Bool) {
        if let action = out.actions.first {
            perform(action)
            return
        }
        guard !pilotActive else { return }
        let asked = out.text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
        // Beside music he would take the song for a question.
        if spoken && settings.followUp && (asked || (talkOn && !voice.musicPlays())) && line.isIdle && pendingAction == nil && consentPrompt == nil {
            promptedOnce = true
            phase = .listening
            voice.listenForCommand(timeout: asked ? 6 : 4)
        } else {
            standDown()
        }
    }

    /// Opens a preapproved action at once, or presents the approval sheet for any other. One that cannot
    /// be shown now (app not on screen, pilot open, another prompt up) waits. An older waiting one is dropped,
    /// or it would open right after this one.
    func perform(_ a: PendingAction) {
        // A locked request's action is never preapproved; it must not push out the one already waiting.
        if DeviceLock.isLocked && !a.preapproved && pendingAction != nil {
            addLog("system", "Your iPhone is locked, so the action already waiting was kept and the new one dropped.")
            return
        }
        dropWaiting()
        open(a)
    }

    private func dropWaiting() {
        guard pendingAction != nil else { return }
        pendingAction = nil
        addLog("system", "A newer action has replaced the one that was waiting.")
    }

    /// An action nobody is waiting on (a background job's): shown if Alfred is idle,
    /// else kept for the end of the turn. False if another already waits, so this one was not kept.
    @discardableResult
    func keepDraft(_ a: PendingAction) -> Bool {
        guard pendingAction == nil else { return false }
        if line.isIdle && (phase == .listening || phase == .sleeping) && voice.mode != .command {
            perform(a)
        } else {
            keep(a)
            if line.isIdle && consentPrompt != nil { standDown() }   // it comes up once that sheet closes
        }
        return true
    }

    /// Stores a waiting action: not lost, and not counted as refused.
    private func keep(_ a: PendingAction) {
        dropWaiting()
        pendingAction = a
        actionKept = true
        ActionLogStore.shared.record(tool: a.tool, outcome: .waited, code: "needs_approval")
        guard UIApplication.shared.applicationState != .active else { return }
        let note = waitingNote(a)
        Task {
            await Notify.schedule(
                title: note.title,
                body: note.body,
                at: Date().addingTimeInterval(1),
                info: ["action": "review_pending"],
                id: Self.waitingNotificationID
            )
            if pendingAction == nil { Self.clearWaitingNotification() }   // opened or dropped before this was scheduled
        }
    }

    /// Never names recipients, message bodies, call details or destinations: it stands on the Lock Screen.
    func waitingNote(_ a: PendingAction) -> (title: String, body: String) {
        ("\(settings.name): action waiting", a.preapproved ? Self.opensLater : "Open Alfred to review a prepared action. Nothing has been sent or run.")
    }

    private static let waitingNotificationID = "action-waiting"

    private static func clearWaitingNotification() {
        Notify.cancel(waitingNotificationID, shownToo: true)
    }

    private static let opensLater = "Open Alfred and I'll open that for you, master."

    private func hold(_ a: PendingAction) {
        keep(a)
        if UIApplication.shared.applicationState != .active && !pilotActive && voice.mode == .busy {
            let line = a.preapproved ? Self.opensLater : "I need you to open Alfred to approve that, master."
            addLog(settings.name, line)
            phase = .speaking
            voice.speak(line) { [weak self] in self?.standDown() }
        } else {
            standDown()
        }
    }

    /// A preapproved (owner-direct, reversible) action needs no sheet. Every other one needs an in-app
    /// approval, and outside or unmarked origins also device-owner authentication.
    private func open(_ a: PendingAction) {
        guard !DeviceLock.isLocked, UIApplication.shared.applicationState == .active, !pilotActive, consentContinuation == nil,
              consentPrompt == nil, a.preapproved || !pilotOpen else { hold(a); return }
        phase = .preparing
        if a.preapproved { openAndLog(a); return }
        let backgrounds = backgroundCount, stopsBefore = stops
        /// Stop was pressed meanwhile, perhaps during Face ID: nothing opens and nothing more is said.
        func wasStopped() -> Bool {
            guard stops != stopsBefore else { return false }
            ActionLogStore.shared.record(tool: a.tool, outcome: .declined, code: "stopped")
            standDown()
            return true
        }
        Task {
            if wasStopped() { return }
            // Checked again with nothing suspending before the prompt: another may have got in first.
            guard canAsk, !pilotOpen else { hold(a); return }
            let what = a.label.components(separatedBy: "; ")[0]
            let approved = await requestConsent(
                title: "Approve this action?",
                message: a.approvalMessage,
                approveTitle: "Approve & open",
                phase: .approving,
                spokenYes: !ActionGate.needsOwner(a.origin),
                spoken: "Shall I go ahead? \(what).",
                endsTurn: true
            )
            if wasStopped() { return }
            guard approved else {
                if await leftScreen(since: backgrounds) { hold(a) } else { refuse(a, code: "consent_denied") }
                return
            }

            if ActionGate.needsOwner(a.origin) {
                phase = .approving
                let reason = ActionGate.reason(assistant: settings.name, label: a.label)
                let confirmed = await ownerConfirms(reason)
                if wasStopped() { return }
                guard confirmed else {
                    if await leftScreen(since: backgrounds) { hold(a) } else { refuse(a, code: "not_confirmed") }
                    return
                }
            }
            phase = .executing
            openAndLog(a)
        }
    }

    /// After a "no": whether the app left the screen meanwhile, so nobody actually refused.
    func leftScreen(since backgrounds: Int) async -> Bool {
        let active = await waitUntilActive()
        return !active || backgroundCount != backgrounds
    }

    private func refuse(_ a: PendingAction, code: String) {
        ActionLogStore.shared.record(tool: a.tool, outcome: .declined, code: code)
        addLog(settings.name, ActionGate.declined)
        guard !pilotActive else { standDown(); return }
        phase = .speaking
        voice.speak(ActionGate.declined) { [weak self] in self?.standDown() }
    }

    /// Shows an approval dialog and suspends the tool until the owner makes a choice.
    /// A missing UI, a backgrounded app, a second request, or cancellation fails closed.
    /// In a voice turn the question is also asked aloud. A spoken "no" always declines; a spoken "yes"
    /// approves only with `spokenYes`, which is for requests that need no Face ID.
    /// `endsTurn`: the asker stands down itself afterwards, so nothing that waited may come up before that.
    func requestConsent(title: String, message: String, approveTitle: String = "Allow", phase promptPhase: Phase = .reading,
                        spokenYes: Bool = false, spoken: String? = nil, choice: ConsentChoice? = nil, endsTurn: Bool = false,
                        aloudOnly: Bool = false) async -> Bool {
        guard aloudOnly ? canAskAloud : (canAsk && !pilotOpen) else { return false }

        let requestID = UUID()
        let previousPhase = phase, t = turn
        sheetAsker = QuestionLine.asking
        asking = true
        phase = promptPhase
        consentPrompt = ConsentPrompt(id: requestID, title: title, message: message, approveTitle: approveTitle, choice: choice, spoken: spoken ?? title)

        let approved = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    consentPrompt = nil
                    continuation.resume(returning: false)
                    return
                }
                consentRequestID = requestID
                consentContinuation = continuation
                if aloudOnly {
                    aloudOnlyID = requestID
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: UInt64(Self.aloudLimit * 1_000_000_000))
                        self?.giveUpAloud(requestID)
                    }
                }
                if voice.mode == .busy {
                    let how = spokenYes ? "Yes or no?" : "That needs your approval on screen, master."
                    askAloud("\(consentPrompt?.spoken ?? title) \(how)", id: requestID, spokenYes: spokenYes, again: true)
                }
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
        asking = false
        // The question that was thinking, or the answer being spoken, may have been cut short under the sheet.
        if phase == promptPhase { phase = [.thinking, .speaking].contains(previousPhase) && turn != t && line.isIdle ? (voice.isRunning && settings.alwaysListen ? .listening : .sleeping) : settled(previousPhase) }
        if endedUnderSheet && (!endsTurn || turn != t) && voice.mode != .speaking { standDown() }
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
        // Answered by tap or cancelled while Alfred was still asking or listening.
        if let ask = voiceAnswer, requestID == nil || ask.id == requestID {
            voiceAnswer = nil
            voice.hush()
        }
        continuation?.resume(returning: approved)
    }

    // MARK: the spoken answer
    /// The mic is closed while he speaks and opens only afterwards, so he never answers himself.
    private func askAloud(_ line: String, id: UUID, spokenYes: Bool, again: Bool) {
        voiceAnswer = (id, spokenYes, again)
        voice.speak(line) { [weak self] in
            guard let self = self, self.consentPrompt?.id == id else { return }
            self.voice.listenForCommand(timeout: 6)
            if self.voice.mode != .command { self.giveUpAloud(id) }   // no microphone, so no answer can come
        }
    }

    /// A question asked from another app that will get no answer is a no. Back in Alfred, the sheet waits as usual.
    private func giveUpAloud(_ id: UUID) {
        guard aloudOnlyID == id, consentPrompt?.id == id, AppAway.isAway else { return }
        resolveConsent(false, requestID: id)
    }

    private func heardAnswer(_ text: String, _ ask: (id: UUID, spokenYes: Bool, again: Bool)) {
        voiceAnswer = nil
        guard consentPrompt?.id == ask.id else { return }
        let answer = Self.spokenAnswer(text)
        if answer == false || (answer == true && ask.spokenYes) {
            addLog("you", text)
            Routines.shared.heardNo(text)
            // A yes to a locked iPhone may be anyone's.
            resolveConsent(answer == true && !(aloudOnlyID == ask.id && DeviceLock.isLocked), requestID: ask.id)
        } else if ask.again {
            let line = ask.spokenYes ? "Forgive me, master: yes or no?" : "That one needs your approval on screen, master."
            askAloud(line, id: ask.id, spokenYes: ask.spokenYes, again: false)
        } else {
            giveUpAloud(ask.id)
        }
        // Still unclear in Alfred: the sheet waits for a tap.
    }

    /// Heard while a sheet is up that Alfred is not asking about: only a clear "no" counts, all else is ignored.
    private func heardOverSheet(_ text: String, _ id: UUID) {
        greetNext = false
        promptedOnce = false
        voice.resume()
        guard Self.spokenAnswer(text) == false else { return }
        addLog("you", text)
        Routines.shared.heardNo(text)
        resolveConsent(false, requestID: id)
    }

    /// A call, Siri, an alarm or the microphone going off cut the turn short: a sheet stays up for a tap, and a
    /// reply's action waits for voiceSettled() or the return to the app. What a call does to the work: cutShort().
    func voiceInterrupted() {
        keepSpeakingAction()
        promptedOnce = false
        guard voiceAnswer != nil || voice.mode == .command else { return }
        voiceAnswer = nil
        voice.hush()
        if let id = aloudOnlyID { giveUpAloud(id) }
    }

    /// The voice engine has restarted or stopped: ends the turn that was cut short, but not one still at work.
    /// He doesn't begin to talk by himself here: the agenda waits for the owner.
    func voiceSettled() {
        if [.sleeping, .listening, .heard].contains(phase) { standDown(agenda: false) }
    }

    /// The sample in Settings. A turn it cuts off ends after it.
    func previewVoice() {
        let cut = phase == .speaking || voice.mode == .command, t = turn
        voice.speak("At your service, master. All systems are online.") { [weak self] in
            guard let self = self else { return }
            if cut && self.turn == t { self.standDown() } else { self.voice.resume() }
        }
    }

    /// `text` in lowercase words without punctuation, wake words or `also`.
    static func nameless(_ text: String, also: [String] = ["please", "master"]) -> String {
        // Longest first, so "hey alfred" goes whole; a wake word may be several words.
        let ignored = (["alfred", "jarvis", "ultron"] + also + shared.voice.variants().keys).map(plain).sorted { $0.count > $1.count }
        var words = " \(plain(text)) "
        for w in ignored where !w.isEmpty {
            while let r = words.range(of: " \(w) ") { words.replaceSubrange(r, with: " ") }
        }
        return words.trimmingCharacters(in: .whitespaces)
    }

    private static func plain(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").split { !$0.isLetter && !$0.isNumber && $0 != "'" }.joined(separator: " ")
    }

    /// "Hey Alfred" and no more. "OK, Alfred" is not: it may answer a question.
    static func isOnlyName(_ text: String) -> Bool {
        let rest = nameless(text, also: [])
        return ["", "hey"].contains(rest) && rest != plain(text)
    }

    /// True or false only when the whole utterance is a clear yes or no; anything else is nil.
    static func spokenAnswer(_ text: String) -> Bool? {
        let words = nameless(text)
        if ["yes", "approve", "approved", "yes approve", "go ahead", "yes go ahead", "do it", "yes do it"].contains(words) { return true }
        if ["no", "stop", "cancel", "no thanks", "no thank you", "don't", "no don't", "do not", "never mind", "nevermind", "decline", "deny"].contains(words) { return false }
        return nil
    }

    /// Opens the action and logs how it ended: one line per queued action.
    private func openAndLog(_ a: PendingAction) {
        let tool = a.tool
        // These destinations open a composer, call confirmation, search results, or a route;
        // Alfred has not sent the message, completed the call, started playback, or begun navigation.
        let leavesFinalStepToOwner = ["send_message", "send_email", "call", "directions", "play_music"].contains(tool)
        openedAt = Date()
        UIApplication.shared.open(a.url, options: [:]) { [weak self] ok in
            let outcome: ActionOutcome = !ok ? .failed : (leavesFinalStepToOwner ? .opened : .done)
            let code = !ok ? "open_failed" : (leavesFinalStepToOwner ? "opened_for_review" : "ok")
            ActionLogStore.shared.record(tool: tool, outcome: outcome, code: code)
            Task { @MainActor in
                if ok { UndoStack.shared.opened(tool) }
                if !ok { self?.openedAt = .distantPast }
                self?.standDown()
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
        if info["action"] == "review_pending" { sayIfActionGone() }
        if info["briefing"] != nil || info["brief"] == "morning", !pilotActive, consentPrompt == nil,
           UserDefaults.standard.string(forKey: "lastBriefing") != todayKey { runBriefing() }
        if info["action"] == "arrival_brief", !pilotActive { giveAgenda() }
        if let id = info["routine"] { Routines.shared.tapped(id) }
        if let id = info["job"] {
            let result = jobs.first { $0.id.uuidString == id }?.status ?? "That task's result is gone because the app was closed, master; please ask me again."
            if !log.contains(where: { $0.text == result }) { addLog("\(settings.name) (task)", result) }
        }
    }

    /// A tapped "action waiting" whose action went when iOS closed the app: actions live in memory only.
    private func sayIfActionGone() {
        Task {
            _ = await waitUntilActive()
            guard pendingAction == nil, !actionKept else { return }
            let line = "That action is gone because the app was closed, master; please ask me again."
            addLog(settings.name, line)
            guard canAsk, phase == .sleeping || phase == .listening, voice.mode != .command else { return }
            phase = .speaking
            voice.speak(line) { self.standDown() }
        }
    }

    /// Notifications from older versions carry a message, number or destination in "url" and "label".
    private static func removeOldActionNotifications() async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().filter { $0.content.userInfo["url"] != nil }
        pending.forEach { Notify.cancel($0.identifier) }
        let delivered = await center.deliveredNotifications().filter { $0.request.content.userInfo["url"] != nil }
        delivered.forEach { Notify.cancel($0.request.identifier, shownToo: true) }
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
        // Not marked as given, so the owner still gets it.
        guard !DeviceLock.isLocked else { briefingHeld = todayKey; tell(DeviceLock.line, priority: .urgent); return }
        briefingHeld = nil
        UserDefaults.standard.set(todayKey, forKey: "lastBriefing")
        let topics = settings.newsTopics.isEmpty ? "the top stories" : settings.newsTopics
        addLog("you", "Morning briefing")
        run("Give me my morning briefing: greet me, today's date, the weather here, my calendar for today, reminders due today, and two or three headlines about \(topics). Keep it under 45 seconds when spoken.", speak: true, appPrompt: true)
    }

    // MARK: background tasks you can watch and cancel
    func startJob(_ prompt: String) {
        let id = UUID()
        jobs.insert(BackgroundJob(id: id, title: String(prompt.prefix(70)), status: "Working…", task: nil), at: 0)
        let name = settings.name
        let t = Task { [weak self] in
            var result: String
            var draft: PendingAction?
            do {
                let out = try await Agent.run(prompt, maxSteps: 12, useHistory: false)
                result = out.text
                draft = out.actions.first
            }
            catch is CancellationError { result = "Cancelled." }
            catch { result = (error as? JarvisError)?.message ?? error.localizedDescription }
            if Task.isCancelled { return }   // stopped or erased: cancelJob() has said so, and nothing has finished
            if var action = draft, let self {
                // A job is not the owner asking now: its action always gets the sheet and Face ID.
                action.preapproved = false
                action.origin = .outsideContent
                if !self.keepDraft(action) { result += " I could not keep the prepared action, master; please ask me again." }
            }
            self?.updateJob(id, status: result)
            self?.addLog("\(name) (task)", result)
            await Notify.schedule(title: "\(name) finished a task", body: "Open Alfred to see the result.", at: Date().addingTimeInterval(1), info: ["job": id.uuidString])
        }
        if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].task = t }
    }
    func cancelJob(_ id: UUID) {
        if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].task?.cancel(); jobs[i].status = "Cancelled." }
    }
    private func updateJob(_ id: UUID, status: String) {
        if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].status = status }
    }
}
