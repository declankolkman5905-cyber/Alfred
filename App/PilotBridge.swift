import Foundation
import ImageIO
import UIKit
import UltronKit
import UserNotifications

/// Connects UltronKit's PilotRun to the iPhone: the shared screen, the model, the owner's
/// confirmation, speech and links. The decisions (parsing, risk, step cap) live in PilotRun.
@MainActor
final class PilotController: ObservableObject {
    /// How the last run ended, for the pilot deck and the outcome banner.
    enum Ending: Equatable { case finished, stopped, failed }

    /// A high-risk step waiting for the owner's Allow or Stop.
    struct Confirmation: Identifiable {
        let id = UUID()
        /// What Jarvis will do, in words: the spoken instruction, or the link or Shortcut name.
        let summary: String
        /// Every reason the step is high risk (PilotRule.explanation).
        let reasons: [String]
    }

    @Published private(set) var waiting = false { didSet { FloatingLink.changed() } }
    private var shareWait: Task<Void, Never>?
    @Published private(set) var entries: [PilotLogEntry] = []
    /// The latest instruction Jarvis spoke. The only model text shown.
    @Published private(set) var spoken: String?
    @Published private(set) var running = false { didSet { FloatingLink.changed() } }
    @Published private(set) var outcome: String?
    @Published private(set) var ending: Ending?
    @Published var confirmation: Confirmation? { didSet { LockButler.shared.refresh() } }
    /// A step needs the owner, who is still in another app.
    var needsOwner = false { didSet { LockButler.shared.refresh() } }

    /// How long Jarvis waits for the owner to come back before treating the step as declined.
    static let awayLimit: TimeInterval = 120

    /// The open confirmation: answered exactly once, by Allow, Stop, a dismissed sheet or the deadline.
    private struct PendingConfirmation {
        let id: UUID
        /// Unanswered by then, the step is declined, whether Jarvis is in front or not.
        let deadline: Date
        let continuation: CheckedContinuation<Bool, Never>
        var notified = false
    }

    private let stopFlag = PilotFlags()
    /// Told when a wait or a run is over.
    var onOver: (() -> Void)?
    private(set) var goal = ""
    private var task: Task<Void, Never>?
    private var pending: PendingConfirmation?
    private var confirmWatch: Task<Void, Never>?
    /// The wait for the pilot's current line; only the matching token's callback can end it.
    private var speechWait: (token: Int, continuation: CheckedContinuation<Void, Never>)?
    private var speechToken = 0
    /// A sentence from the app (LLM or UltronHost) explaining the last failure. Never model text.
    private var problem: String?
    /// The frame the model saw last, for showing where it points.
    private var seen: PilotFrame?
    private var saidAllowMe = false
    private var ownerAway = false
    private var unanswered = false

    // MARK: run and stop

    /// Begins by itself once the owner has tapped Start Broadcast and gone to another app.
    /// `sharing`: the screen was already being shared when he was asked.
    func startWhenShared(goal: String, sharing: Bool = false) {
        let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !running, !waiting, !goal.isEmpty else { return }
        FloatingLink.pilot = self
        self.goal = goal
        waiting = true
        outcome = nil
        ending = nil
        Assistant.shared.pilot = self
        let asked = Date()
        Assistant.shared.voice.beginKeepAlive() // iOS would suspend Alfred when the owner goes to the other app.
        shareWait = Task { [weak self] in
            let deadline = Date().addingTimeInterval(120)
            var shared = sharing
            while !Task.isCancelled, Date() < deadline {
                // The owner has ended the sharing again: nothing left to wait for. A call only interrupts it.
                if SharedScreen.isLive { shared = true } else if shared && !SharedScreen.state.isRunning { break }
                if SharedScreen.isLive, let other = SharedScreen.folder?.status?.other, other > asked,
                   self.map({ Assistant.shared.mayBegin($0) }) == true {
                    break
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.waiting = false
                let seen = SharedScreen.isLive && (SharedScreen.folder?.status?.other ?? .distantPast) > asked
                if seen {
                    self.start(goal: goal)
                    if !self.running {
                        Assistant.shared.voice.endKeepAlive()
                        self.onOver?()
                    }
                } else {
                    let line = SharedScreen.isLive ? ShareState.onlyAlfred : SharedScreen.state.line
                    self.outcome = line
                    self.ending = .failed
                    self.onOver?()
                    Task { @MainActor in
                        // The owner may be in the other app, waiting for him to begin.
                        if UIApplication.shared.applicationState != .active {
                            await Notify.schedule(title: "\(Settings.shared.name): the pilot didn't begin", body: line, at: Date().addingTimeInterval(1))
                        }
                        if !self.running && !self.waiting { Assistant.shared.voice.endKeepAlive() }
                    }
                }
            }
        }
    }

    func start(goal: String) {
        if waiting {
            shareWait?.cancel()
            shareWait = nil
            waiting = false
        }
        let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !running, !goal.isEmpty, SharedScreen.isLive else { return }
        stopFlag.reset()
        entries = []
        spoken = nil
        outcome = nil
        ending = nil
        problem = nil
        ownerAway = false
        unanswered = false
        dropSeen()
        FloatingLink.pilot = self
        running = true
        Assistant.shared.pilot = self
        // The pilot and the Assistant share one VoiceEngine: the Assistant stands aside until the run ends.
        Assistant.shared.pilotBegan()
        let run = PilotRun(goal: goal, dependencies: dependencies())
        task = Task { [weak self] in
            let result = await run.run()
            await self?.sayFarewell(result)
            Assistant.shared.pilotEnded()
            self?.finish(result)
        }
    }

    /// The emergency stop: sets the flag, cancels the run and answers any open question with no.
    func stop() {
        dropSeen()
        if waiting {
            shareWait?.cancel()
            shareWait = nil
            waiting = false
            ending = .stopped
            outcome = "Stopped. Nothing more will happen."
            Assistant.shared.voice.endKeepAlive()
            onOver?()
            return
        }
        guard running else { return }
        stopFlag.stop()
        task?.cancel()
        resolveConfirmation(nil, allowed: false)
        Assistant.shared.voice.stopSpeaking()
        endSpeech(nil)
    }

    func allow(_ id: UUID) { resolveConfirmation(id, allowed: true) }

    private func finish(_ result: PilotOutcome) {
        dropSeen()
        running = false
        task = nil
        confirmation = nil
        Self.clearNotification(Self.notificationID)
        Self.clearNotification(Self.confirmNotificationID)
        ending = Self.ending(for: result, stopped: stopFlag.isStopped)
        outcome = Self.describe(result, stopped: stopFlag.isStopped, ownerAway: ownerAway,
                                unanswered: unanswered, problem: problem)
        onOver?()
    }

    /// Maps how a run ended to the three states the pilot deck shows.
    nonisolated static func ending(for result: PilotOutcome, stopped: Bool) -> Ending {
        if stopped { return .stopped }
        switch result {
        case .done: return .finished
        case .stopped, .declined: return .stopped
        case .stepCap, .refused, .failed: return .failed
        }
    }

    private func sayFarewell(_ result: PilotOutcome) async {
        guard let line = lastWord(result) else { return }
        await Notify.schedule(title: Settings.shared.name, body: line, at: Date().addingTimeInterval(1))
        await speak(line)
    }

    /// The fixed line to say, if any. A run asked for by voice has no sheet, so why it stopped waits in the conversation.
    func lastWord(_ result: PilotOutcome) -> String? {
        guard let line = Self.farewell(result, stopped: stopFlag.isStopped, away: AppAway.isAway) else { return nil }
        if case .done = result { return line }
        Assistant.shared.addLog("\(Settings.shared.name) (pilot)", Self.describe(result, stopped: false, ownerAway: ownerAway, unanswered: unanswered, problem: problem))
        return line
    }

    /// An owner in another app is told that the run is over; who says stop knows it.
    /// Fixed words, never the model's: they can show on a locked screen.
    nonisolated static func farewell(_ result: PilotOutcome, stopped: Bool, away: Bool) -> String? {
        guard away, !stopped else { return nil }
        switch result {
        case .done: return "I've finished, master."
        case .stopped: return nil
        case .stepCap, .refused, .declined, .failed: return "I had to stop, master. Open me to see why."
        }
    }

    static func describe(_ result: PilotOutcome, stopped: Bool, ownerAway: Bool, unanswered: Bool = false,
                         problem: String?) -> String {
        if stopped { return "Stopped. Nothing more will happen." }
        if unanswered, case .declined = result { return "You didn't answer within 2 minutes, so the pilot stopped." }
        switch result {
        case .done: return "Done."
        case .stepCap: return "Stopped after \(PilotRun.stepLimit) steps without finishing."
        case .stopped: return "Stopped. Nothing more will happen."
        case let .refused(reason):
            return reason.hasSuffix(".") ? reason : "Alfred stopped because \(reason)."
        case .declined:
            return ownerAway ? "You weren't back in Alfred within 2 minutes, so the pilot stopped."
                             : "You declined a step, so the pilot stopped."
        case let .failed(reason):
            if ownerAway { return "You weren't back in Alfred within 2 minutes, so the pilot stopped." }
            return problem ?? "The pilot stopped: \(reason)."
        }
    }

    // MARK: the floating window

    func keep(_ frame: PilotFrame) {
        if !stopFlag.isStopped { seen = frame }
    }

    /// Shows where `action` points on the kept frame. Any other step takes the hand away.
    @discardableResult
    func show(_ action: PilotAction) -> Pointed? {
        guard !stopFlag.isStopped else { return nil }
        guard case let .point(x, y, text, _) = action, let frame = seen, frame.width > 0, frame.height > 0,
              let source = CGImageSourceCreateWithData(frame.jpeg as CFData, nil),
              let picture = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { FloatingLink.clearTarget(); return nil }
        let spot = CGPoint(x: min(max(Double(x) / Double(frame.width), 0), 1),
                           y: min(max(Double(y) / Double(frame.height), 0), 1))
        FloatingLink.pointed(picture: picture, spot: spot, caption: String(text.prefix(80)))
        return Pointed(picture: picture, spot: spot, text: text)
    }

    struct Pointed {
        var picture: CGImage
        var spot: CGPoint
        var text: String
    }

    /// He taps the spot himself where he may (HandLink); otherwise he only points and the owner taps.
    private func touch(_ action: PilotAction, asked: Bool) async -> HandLink.Outcome {
        guard let pointed = show(action) else { return .yours(line: nil) }
        let flags = stopFlag
        return await HandLink.shared.tap(pointed.spot, says: pointed.text, asked: asked, isStopped: { flags.isStopped }) {
            // The screen may have moved on since the model looked at it.
            guard let now = try? Self.readFrame(), let source = CGImageSourceCreateWithData(now.jpeg as CFData, nil),
                  let picture = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
            return HandSight.same(pointed.picture, picture, around: pointed.spot)
        }
    }

    /// The first tap is announced; after each one the app gets a moment to show what it did.
    private func afterTap() async {
        let tapped = Date(), flags = stopFlag
        if !saidAllowMe {
            saidAllowMe = true
            await speak("Allow me, master.")
        }
        await Self.waitForPicture(after: tapped.addingTimeInterval(0.7), limit: 4, isStopped: { flags.isStopped }) { try? Self.readFrame().capturedAt }
    }

    /// A picture from before the tap would make the model tap the same button again.
    static func waitForPicture(after: Date, limit: TimeInterval, isStopped: () -> Bool, taken: () -> Date?) async {
        let deadline = Date().addingTimeInterval(limit)
        while !isStopped(), !Task.isCancelled, Date() < deadline {
            if let taken = taken(), taken > after { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    private func dropSeen() {
        seen = nil
        FloatingLink.clearTarget()
    }

    // MARK: the adapters

    private func dependencies() -> PilotDependencies {
        let flags = stopFlag
        return PilotDependencies(
            frame: { try Self.readFrame() },
            decide: { [weak self] goal, frame, history in
                await self?.keep(frame)
                do {
                    let reply = try await LLM.ask(Self.prompt(goal: goal, history: history, taps: await HandLink.shared.mayTry),
                                                  image: ImageInput(mime: "image/jpeg", base64: frame.jpeg.base64EncodedString()),
                                                  system: PilotPrompt.system(width: frame.width, height: frame.height))
                    await self?.setProblem(nil)
                    return reply
                } catch {
                    if let message = (error as? JarvisError)?.message { await self?.setProblem(message) }
                    throw error
                }
            },
            confirm: { [weak self] step, reasons in
                guard let self, !flags.isStopped else { return false }
                let allowed = await self.askOwner(action: step.action, reasons: reasons)
                if allowed { flags.setConfirmed(step.action) }
                return allowed
            },
            perform: { [weak self] action in
                guard let self else { throw CancellationError() }
                // True only for the high-risk step the owner just allowed.
                var confirmed = flags.takeConfirmed(action)
                switch action {
                case .point, .say:
                    let outcome = await self.touch(action, asked: confirmed)
                    guard let text = action.spokenText else { return }
                    switch outcome {
                    case .tapped: await self.afterTap()
                    case let .yours(line): await self.speak([text, line].compactMap { $0 }.joined(separator: " "))
                    }
                case .openURL, .runShortcut:
                    var target: URL?
                    if case let .openURL(url) = action { target = url }
                    if case let .runShortcut(name) = action { target = URL(string: Tools.shortcutLink(name, "")) }
                    guard let url = target else { throw JarvisError(message: "That step couldn't be turned into a link.") }
                    let open = OwnerApprovalRules.pilotOpen(url)
                    guard open != .refused else { throw JarvisError(message: "That kind of link isn't allowed.") }
                    // PilotRun asks before a contact link or a Shortcut; a web link it leaves to the model's own rating.
                    if !confirmed {
                        confirmed = await self.askOwner(action: action, reasons: [open == .web ? "it opens a web link" : "it leaves Alfred"])
                        guard confirmed else {
                            await self.setProblem("That link wasn't allowed, so the pilot stopped.")
                            throw CancellationError()
                        }
                    }
                    // iOS opens links and shows Face ID only while Jarvis is in front.
                    guard await self.waitForOwner() else { throw CancellationError() }
                    if open == .web {
                        do {
                            try await Self.openWithApprovalUnlessStopped(url, reason: "Allow Alfred to open a link", flags: flags)
                        } catch {
                            if let message = (error as? JarvisError)?.message { await self.setProblem(message) }
                            throw error
                        }
                    } else if case let .ownerCheck(reason) = open {
                        guard await Assistant.shared.ownerConfirms(reason) else {
                            await self.setProblem("I couldn't verify the device owner, so the pilot stopped.")
                            throw CancellationError()
                        }
                        let opened = try await Self.openUnlessStopped(url, flags: flags)
                        guard opened else {
                            await self.setProblem("iOS couldn't open that link.")
                            throw JarvisError(message: "iOS couldn't open that link.")
                        }
                    }
                case .wait, .done:
                    return
                }
            },
            isStopped: { flags.isStopped },
            log: { [weak self] entry in
                PilotLog.append(entry)
                Task { @MainActor in self?.record(entry) }
            })
    }

    /// Opens `url` unless Stop was pressed. The stop check and the open run on the main actor with no
    /// suspension point between them, so a Stop handled first always wins. Returns whether iOS opened it.
    @MainActor
    private static func openUnlessStopped(_ url: URL, flags: PilotFlags) async throws -> Bool {
        guard !flags.isStopped, !Task.isCancelled else { throw CancellationError() }
        return await withCheckedContinuation { continuation in
            UIApplication.shared.open(url, options: [:]) { continuation.resume(returning: $0) }
        }
    }

    /// The Face ID open through UltronHost, entered only if Stop wasn't pressed: the check runs on the
    /// main actor right before the call.
    @MainActor
    private static func openWithApprovalUnlessStopped(_ url: URL, reason: String, flags: PilotFlags) async throws {
        guard !flags.isStopped, !Task.isCancelled else { throw CancellationError() }
        // isCancelled is read by UltronHost after Face ID, off the main actor: a Stop pressed while Face ID
        // was up still wins.
        try await UltronHost.shared.openWithOwnerApproval(url, reason: reason,
                                                          isCancelled: { flags.isStopped || Task.isCancelled })
    }

    private func setProblem(_ message: String?) { problem = message }

    private func record(_ entry: PilotLogEntry) {
        entries.append(entry)
        entries.sort { $0.step < $1.step }
    }

    /// Extra rules for the model when the goal is a chess game or homework.
    nonisolated static func hint(for goal: String) -> String {
        let lower = goal.lowercased()
        let words = Set(lower.split { !$0.isLetter }.map(String.init))
        if words.contains("chess") || words.contains("checkmate") {
            return "\nChess: say exactly one move at a time, as piece, from-square and to-square, for the side the user plays. Look again after the opponent has moved. If you can't read the board for certain, say so instead of guessing. In your first sentence add that chess sites forbid help in live games against other people."
        }
        if words.contains("homework") || words.contains("maths") || words.contains("math") || words.contains("assignment") || words.contains("worksheet") {
            return "\nHomework: read the question on the screen, explain the way in short steps, and give the final answer when the user asks for it. If you can't read something, say so."
        }
        return ""
    }

    /// The goal plus a compact JSON history of earlier steps.
    nonisolated static func prompt(goal: String, history: [PilotHistoryEntry], taps: Bool = false) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = (try? encoder.encode(history)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return "Goal: \(goal)\(hint(for: goal))\nEarlier steps (JSON): \(json)"
            + "\nIf the screen shows only the Home Screen, the app switcher or Alfred himself, the user is still on the way to the app: reply wait, not done, unless the goal is on that screen."
            + "\nA small floating window with a butler is Alfred himself; ignore it and never point at it."
            + (taps ? "\nWhere it is safe, a point step is tapped for the owner. Point at the middle of the target, call it by the name written on it, and check on the next screen whether it worked." : "")
    }

    /// The latest shared-screen frame: its bytes, pixel size and modification time.
    nonisolated static func readFrame() throws -> PilotFrame {
        guard let folder = SharedScreen.folder else { throw JarvisError(message: ShareState.noFolder.line) }
        let url = folder.place(.screen)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let capturedAt = attributes[.modificationDate] as? Date else {
            throw JarvisError(message: "Screen sharing is off.")
        }
        let jpeg = try Data(contentsOf: url)
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            throw JarvisError(message: "The shared screen couldn't be read.")
        }
        return PilotFrame(jpeg: jpeg, width: width, height: height, capturedAt: capturedAt)
    }

    // MARK: the owner

    private static let notificationID = "pilot-continue"
    private static let confirmNotificationID = "pilot-confirm"

    /// Removes a notification whether it is still scheduled or already on the Lock Screen.
    private static func clearNotification(_ id: String) {
        Notify.cancel(id, shownToo: true)
    }

    /// Waits until Jarvis is in front, after a "tap to continue" notification when it isn't.
    /// Returns false on stop, or when the owner hasn't come back within two minutes.
    private func waitForOwner() async -> Bool {
        if UIApplication.shared.applicationState == .active { return !stopFlag.isStopped }
        needsOwner = true
        defer { needsOwner = false }
        await Notify.schedule(title: "\(Settings.shared.name): tap to continue",
                              body: "The screen pilot needs you in Alfred.",
                              at: Date().addingTimeInterval(1), id: Self.notificationID)
        let deadline = Date().addingTimeInterval(Self.awayLimit)
        while UIApplication.shared.applicationState != .active {
            if stopFlag.isStopped || Task.isCancelled { return false }
            if Date() >= deadline { ownerAway = true; return false }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        Self.clearNotification(Self.notificationID)
        return !stopFlag.isStopped
    }

    /// What the sheet says. A link is shown whole: its end can carry data from the screen.
    nonisolated static func summary(_ action: PilotAction) -> String {
        switch action {
        case let .openURL(url): return "Open \(url.absoluteString)"
        case let .runShortcut(name): return "Run the Shortcut “\(name)”"
        default: return action.spokenText ?? action.name
        }
    }

    private func askOwner(action: PilotAction, reasons: [String]) async -> Bool {
        guard await waitForOwner() else { return false }
        guard !stopFlag.isStopped else { return false }
        let request = Confirmation(summary: Self.summary(action), reasons: reasons)
        return await withCheckedContinuation { continuation in
            pending = PendingConfirmation(id: request.id, deadline: Date().addingTimeInterval(Self.awayLimit),
                                          continuation: continuation)
            confirmation = request
            confirmWatch = Task { [weak self] in
                while self?.watchConfirmation(request.id) == true {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            }
        }
    }

    /// One look at the open confirmation `id`: declines it once its time is up, and the first time Jarvis
    /// is in the background, posts one notification. Returns whether to keep watching.
    private func watchConfirmation(_ id: UUID) -> Bool {
        guard let open = pending, open.id == id else { return false }
        if Date() >= open.deadline {
            resolveConfirmation(id, allowed: false)
            return false
        }
        if !open.notified, UIApplication.shared.applicationState == .background {
            pending?.notified = true
            let title = "\(Settings.shared.name) is waiting for your OK"
            Task { [weak self] in
                await Notify.schedule(title: title,
                                      body: "Open Alfred to allow or stop the pilot's next step. It's declined after 2 minutes.",
                                      at: Date().addingTimeInterval(1), id: Self.confirmNotificationID)
                // Answered while the notification was being scheduled: take it back.
                if self?.pending?.id != id { Self.clearNotification(Self.confirmNotificationID) }
            }
        }
        return true
    }

    /// Answers the open confirmation exactly once. With an id, only that confirmation is answered, so a
    /// late dismissal of an earlier sheet can't decline the next one; nil answers whichever is open (Stop).
    /// A dismissed sheet, or an Allow after the deadline, counts as no.
    func resolveConfirmation(_ id: UUID?, allowed: Bool) {
        guard let open = pending, id == nil || id == open.id else { return }
        pending = nil
        confirmWatch?.cancel()
        confirmWatch = nil
        if confirmation?.id == open.id { confirmation = nil }
        Self.clearNotification(Self.confirmNotificationID)
        let inTime = Date() < open.deadline
        if !inTime { unanswered = true }
        open.continuation.resume(returning: allowed && inTime && !stopFlag.isStopped)
    }

    /// Speaks with Jarvis's voice and waits until it finishes (at most 30 seconds, or until Stop).
    /// The Assistant stands aside during a run, so nothing else replaces this line's completion.
    private func speak(_ text: String) async {
        guard !stopFlag.isStopped else { return }
        let voice = Assistant.shared.voice
        // A line still playing past the 30-second cap: stop it and let its cancel callback land first,
        // since VoiceEngine would hand that callback to the next line's completion.
        if voice.mode == .speaking {
            voice.stopSpeaking()
            var waited = 0
            while voice.mode == .speaking && waited < 20 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                waited += 1
            }
        }
        // The owner is just saying something, perhaps "Alfred, stop": let them finish.
        for _ in 0..<100 where voice.mode == .command && !stopFlag.isStopped {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard !stopFlag.isStopped else { return }
        spoken = text
        speechToken += 1
        let token = speechToken
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            speechWait = (token, continuation)
            voice.speak(text) { [weak self, weak voice] in
                voice?.resume()   // so "Alfred, stop" is heard between two lines
                Task { @MainActor in self?.endSpeech(token) }
            }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                self?.endSpeech(token)
            }
        }
    }

    /// Ends the wait for line `token`; a callback from an earlier line does nothing. nil ends any wait (Stop).
    private func endSpeech(_ token: Int?) {
        guard let wait = speechWait, token == nil || token == wait.token else { return }
        speechWait = nil
        wait.continuation.resume()
    }
}

/// The emergency stop and the owner's last Allow, readable from any thread.
final class PilotFlags: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var confirmed: PilotAction?

    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func stop() { lock.lock(); stopped = true; confirmed = nil; lock.unlock() }
    func reset() { lock.lock(); stopped = false; confirmed = nil; lock.unlock() }
    func setConfirmed(_ action: PilotAction) { lock.lock(); confirmed = action; lock.unlock() }

    /// Whether `action` is the one the owner allowed; clears the allowance either way.
    func takeConfirmed(_ action: PilotAction) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let match = confirmed == action
        confirmed = nil
        return match
    }
}

/// The redacted run log: one PilotLogEntry per line, lengths and numbers only.
enum PilotLog {
    private static let queue = DispatchQueue(label: "jarvis.pilot-log")
    /// The log rotates before it would pass this size, keeping one previous file (pilot-log.1.jsonl).
    static let maxBytes = 1_048_576

    static func append(_ entry: PilotLogEntry) {
        guard var line = try? JSONEncoder().encode(entry) else { return }
        line.append(0x0A)
        queue.async {
            let fm = FileManager.default
            guard let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
            let file = dir.appendingPathComponent("pilot-log.jsonl")
            let previous = dir.appendingPathComponent("pilot-log.1.jsonl")
            // Modes are set on every append, not only on create, so a loosened mode doesn't stay loose.
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            let size = ((try? fm.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue ?? 0
            if size > 0 && size + line.count > maxBytes {
                try? fm.removeItem(at: previous)
                try? fm.moveItem(at: file, to: previous)
            }
            if !fm.fileExists(atPath: file.path) {
                fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            for url in [file, previous] where fm.fileExists(atPath: url.path) {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
            guard let handle = try? FileHandle(forWritingTo: file) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }
}

/// What opens the pilot from outside: the start_pilot tool.
struct PilotRequest: Equatable {
    var goal: String
    /// Sharing is still off: open iOS's sheet too, and begin once another app can be seen.
    var sharesFirst = false
    /// A run already going, started from another app: the sheet shows it instead of making its own.
    var adopted: PilotController?

    static func == (a: PilotRequest, b: PilotRequest) -> Bool {
        a.goal == b.goal && a.sharesFirst == b.sharesFirst && a.adopted === b.adopted
    }
}
