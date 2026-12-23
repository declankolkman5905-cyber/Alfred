import Foundation
import SwiftUI

/// How an action ended. The raw value is what the owner reads.
enum ActionOutcome: String, Codable, CaseIterable, Sendable {
    case done = "Done"
    case opened = "Opened for your review"
    case blockedByUltron = "Blocked by ULTRON"
    case waited = "Waited for your approval"
    case declined = "You declined"
    case failed = "Failed"
}

/// One line of the action log. Only fixed fields: no arguments, typed or spoken text, contact
/// names, message bodies, links or image bytes ever reach it.
struct ActionLogEntry: Codable, Identifiable, Sendable, Equatable {
    var id = UUID()
    var time = Date()
    /// A key of `ActionLog.toolNames`.
    var tool: String
    var outcome: ActionOutcome
    /// A key of `ActionLog.reasons`.
    var code: String
    /// Dollars, for a paid model or voice call.
    var cost: Double?
}

/// The fixed vocabulary of the log, and the plain words the owner sees for it. A tool name or
/// reason code outside these tables is stored as "unknown", so nothing a model or a person typed
/// can reach the file.
enum ActionLog {
    static let unknown = "unknown"

    static let toolNames: [String: String] = [
        "send_message": "Text message", "send_email": "Email", "call": "Call", "open_app": "Open an app",
        "open_url": "Open a link", "directions": "Directions", "play_music": "Play music",
        "run_shortcut": "Run a shortcut", "set_timer": "Timer", "set_alarm": "Alarm", "cancel_timer": "Cancel a timer", "undo": "Undo",
        "start_pilot": "Pilot", "create_reminder": "Reminder", "create_event": "Calendar event",
        "complete_reminder": "Finish reminder", "change_reminder": "Change reminder", "delete_reminder": "Delete reminder",
        "change_event": "Change event", "delete_event": "Delete event",
        "model_call": "Paid reply", "cloud_voice": "Paid voice", "look_at_screen": "Read screen", "find_checkmate": "Read chessboard",
        "read_clipboard": "Read clipboard", "copy_to_clipboard": "Copy to clipboard",
        "remember": "Save memory", "forget": "Delete memory", "search_memory": "Search memory", "save_note": "Save note",
        "get_weather": "Weather lookup", "get_location": "Read location", "device_status": "Read device status",
        "find_contact": "Look up contact", "list_reminders": "Read reminders", "list_events": "Read calendar", "list_timers": "Read timers and alarms",
        "deep_research": "Deep research", "list_agents": "Read custom agents", "run_agent": "Run custom agent",
        "flashlight": "Flashlight", "set_brightness": "Screen brightness", "share_screen": "Share screen", "stop_sharing": "Stop sharing", unknown: "Something else"
    ]

    static let reasons: [String: String] = [
        "ok": "All went as asked.",
        "not_asked": "You hadn't asked me to contact anyone.",
        "bad_input": "I was missing something I needed.",
        "one_action_only": "Only one phone action can happen at a time.",
        "link_not_allowed": "That kind of link isn't allowed.",
        "shortcut_not_listed": "That shortcut isn't one of my helpers.",
        "no_access": "I don't have permission for that yet.",
        "save_failed": "It wouldn't save.",
        "needs_approval": "I waited for you to review this action.",
        "opened_for_review": "The destination opened; any final step remains for you.",
        "not_confirmed": "You said no, or I couldn't confirm it was you.",
        "consent_denied": "You did not approve this access or change.",
        "untrusted_context": "That change was blocked because outside content was involved.",
        "ultron_unclassified": "ULTRON couldn't classify that link.",
        "ultron_refused": "ULTRON refused it.",
        "ultron_limit": "ULTRON's limit held it back for now.",
        "link_unsupported": "That kind of link can't be approved yet.",
        "link_invalid": "The link's address wasn't valid.",
        "not_active": "Alfred wasn't open to ask you.",
        "key_problem": "Your owner key needs a reset.",
        "approval_failed": "The approval didn't go through.",
        "stopped": "You stopped it.",
        "no_result": "It didn't work out.",
        "open_failed": "The phone didn't open it.",
        "paid_call": "A paid call to the cloud.",
        "pilot_open": "The pilot was already open.",
        "board_not_read": "I couldn't read a chessboard.",
        "agent_unreadable": "I couldn't read that agent file.",
        "item_changed": "It had changed, so I left it alone.",
        "nothing_to_change": "It was already like that.",
        unknown: "No reason noted."
    ]

    static func toolName(_ key: String) -> String { toolNames[key] ?? toolNames[unknown] ?? "" }
    static func reason(_ code: String) -> String { reasons[code] ?? reasons[unknown] ?? "" }
}

/// The log's one store: a JSON file in Application Support, newest first, at most 300 entries,
/// with complete file protection. All file work runs off the main thread. Fails closed: a file
/// that is unreadable (the phone is locked) is left alone and new entries wait in memory; a
/// damaged file is moved aside, never overwritten.
final class ActionLogStore: ObservableObject {
    static let shared = ActionLogStore()
    static let maxEntries = 300
    private static let maxFileBytes = 1_000_000
    /// Paid calls close together are one line, so chat turns don't fill the log.
    private static let mergeWindow: TimeInterval = 60
    private static let maxPending = 100

    @Published private(set) var entries: [ActionLogEntry] = []
    /// A plain sentence when something went wrong with the file; nil otherwise.
    @Published private(set) var notice: String?

    private let queue = DispatchQueue(label: "com.myjarvis.app.action-log", qos: .utility)
    // Touched only on `queue`.
    private var held: [ActionLogEntry] = []
    private var pending: [ActionLogEntry] = []
    private var dropped = 0
    private var loaded = false

    private let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ultron", isDirectory: true)
    private var fileURL: URL { directory.appendingPathComponent("action-log.json") }

    /// Changed only by tests: a Mac with a locked screen refuses to write a file with complete protection.
    #if os(iOS)
    var writing: Data.WritingOptions = [.atomic, .completeFileProtection]
    #else
    var writing: Data.WritingOptions = [.atomic]
    #endif

    private enum LoadResult { case ok, unreadable }

    /// Adds one line. Safe from any thread; never blocks it.
    func record(tool: String, outcome: ActionOutcome, code: String, cost: Double? = nil) {
        let entry = ActionLogEntry(tool: ActionLog.toolNames[tool] == nil ? ActionLog.unknown : tool,
                                   outcome: outcome,
                                   code: ActionLog.reasons[code] == nil ? ActionLog.unknown : code,
                                   cost: cost.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
        queue.async { self.add(entry) }
    }

    /// Reads the file for the screen. Call after the owner unlocks.
    func refresh() {
        queue.async { self.flush() }
    }

    /// The entries, newest first, for the problem note. A locked or damaged file gives only what waits in memory.
    func snapshot() async -> [ActionLogEntry] {
        await withCheckedContinuation { done in
            queue.async {
                self.flush()
                done.resume(returning: self.pending.reversed() + self.held)
            }
        }
    }

    /// Empties the log, after the owner confirms. Also clears a damaged-file notice.
    func clear() {
        queue.async {
            self.held = []
            self.pending = []
            self.dropped = 0
            self.loaded = true
            if self.write([]) { self.publish(notice: nil) }
        }
    }

    // MARK: backup

    /// The log without its paid calls: what was spent is told only by the iPhone that spent it. Nil while it can't be read.
    func withoutSpending() async -> [ActionLogEntry]? {
        await withCheckedContinuation { done in
            queue.async {
                self.flush()
                done.resume(returning: self.loaded ? self.held.filter { !Self.isPaid($0) && $0.cost == nil } : nil)
            }
        }
    }

    /// Adds lines from a backup in the room that is left; every line already here stays. Returns the ids of the new ones,
    /// or nil when they could not be saved.
    func add(_ lines: [ActionLogEntry]) async -> [UUID]? {
        await withCheckedContinuation { done in
            queue.async {
                self.flush()
                guard !lines.isEmpty else { return done.resume(returning: []) }
                guard self.loaded else { return done.resume(returning: nil) }
                var ids = Set(self.held.map(\.id))
                let new = lines.filter { !Self.isPaid($0) && $0.cost == nil && ids.insert($0.id).inserted }.map { e in
                    ActionLogEntry(id: e.id, time: e.time, tool: ActionLog.toolNames[e.tool] == nil ? ActionLog.unknown : e.tool,
                                   outcome: e.outcome, code: ActionLog.reasons[e.code] == nil ? ActionLog.unknown : e.code)
                }.sorted { $0.time > $1.time }.prefix(max(0, Self.maxEntries - self.held.count))
                guard !new.isEmpty else { return done.resume(returning: []) }
                let all = (self.held + new).sorted { $0.time > $1.time }
                guard self.write(all) else { return done.resume(returning: nil) }
                self.held = all
                self.publish(notice: nil, keepNotice: true)
                done.resume(returning: new.map(\.id))
            }
        }
    }

    /// Takes the lines `add` added out again.
    func remove(_ ids: [UUID]) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                self.flush()
                let kept = self.held.filter { !ids.contains($0.id) }
                if self.loaded, kept.count < self.held.count, self.write(kept) { self.held = kept; self.publish(notice: nil, keepNotice: true) }
                done.resume()
            }
        }
    }

    // MARK: on the queue

    private func add(_ entry: ActionLogEntry) {
        if Self.isPaid(entry) {
            if let i = pending.indices.last, Self.canMerge(pending[i], entry) {
                pending[i].cost = (pending[i].cost ?? 0) + (entry.cost ?? 0)
                pending[i].time = entry.time
                flush()
                return
            }
            if pending.isEmpty, loaded, let first = held.first, Self.canMerge(first, entry) {
                held[0].cost = (first.cost ?? 0) + (entry.cost ?? 0)
                held[0].time = entry.time
                if write(held) { publish(notice: nil, keepNotice: true) }
                return
            }
        }
        pending.append(entry)
        if pending.count > Self.maxPending {
            dropped += pending.count - Self.maxPending
            pending.removeFirst(pending.count - Self.maxPending)
        }
        flush()
    }

    private static func isPaid(_ e: ActionLogEntry) -> Bool { e.tool == "model_call" || e.tool == "cloud_voice" }

    private static func canMerge(_ a: ActionLogEntry, _ b: ActionLogEntry) -> Bool {
        isPaid(a) && a.tool == b.tool && b.time.timeIntervalSince(a.time) < mergeWindow
    }

    /// Loads if needed, then writes held plus pending. Keeps pending for a later try on any failure.
    private func flush() {
        guard loaded || load() == .ok else { return }
        guard !pending.isEmpty else { publish(notice: nil, keepNotice: true); return }
        let combined = Array((pending.reversed() + held).prefix(Self.maxEntries))
        if write(combined) {
            held = combined
            pending = []
            let lost = dropped > 0 ? "\(dropped) older \(dropped == 1 ? "entry" : "entries") could not be recorded while the phone was locked." : nil
            dropped = 0
            publish(notice: lost, keepNotice: true)
        }
    }

    private func load() -> LoadResult {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { held = []; loaded = true; return .ok }
        // A size that can't be read, or contents that can't be read (the phone is locked), wait for a later try.
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int else { return .unreadable }
        if size > Self.maxFileBytes { return setAsideDamaged() }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([ActionLogEntry].self, from: data) else { return setAsideDamaged() }
        held = Array(decoded.prefix(Self.maxEntries))
        loaded = true
        return .ok
    }

    /// Moves a file that can't be decoded out of the way so it is never overwritten.
    private func setAsideDamaged() -> LoadResult {
        let stamp = Int(Date().timeIntervalSince1970)
        let aside = directory.appendingPathComponent("action-log-damaged-\(stamp).json")
        do {
            try FileManager.default.moveItem(at: fileURL, to: aside)
        } catch {
            publish(notice: "The action log is unreadable, so I'm not writing to it.")
            return .unreadable
        }
        held = []
        loaded = true
        publish(notice: "The old action log was damaged. I set it aside and started a new one.")
        return .ok
    }

    private func write(_ list: [ActionLogEntry]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(list)
            try data.write(to: fileURL, options: writing)
            return true
        } catch {
            return false
        }
    }

    private func publish(notice: String?, keepNotice: Bool = false) {
        let list = held
        DispatchQueue.main.async {
            self.entries = list
            if !keepNotice || notice != nil { self.notice = notice }
        }
    }
}

// MARK: - Screen

/// Settings, Diagnostics, Action log. Locked behind Face ID or the passcode; locks again whenever
/// Alfred leaves the screen.
struct ActionLogView: View {
    @StateObject private var store = ActionLogStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var unlocked = false
    @State private var checking = false
    @State private var failedToUnlock = false
    @State private var confirmClear = false

    var body: some View {
        Group {
            if unlocked { logList } else { lockedView }
        }
        .eveningPage()
        .navigationTitle("Action log")
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { unlocked = false }
        }
        .confirmationDialog("Clear the whole log, master?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear log", role: .destructive) { store.clear() }
            Button("Keep it", role: .cancel) {}
        }
    }

    private var lockedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield").font(.system(size: 48)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("This is for your eyes only, master.").font(.headline)
            Button(checking ? "Checking…" : "Unlock with Face ID") { unlock() }
                .buttonStyle(.borderedProminent)
                .disabled(checking)
                .accessibilityHint("Shows what Alfred has done for you")
            if failedToUnlock {
                Text("I couldn't confirm it was you. Set a passcode on this iPhone if you haven't, then try again.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding()
        .onAppear { if !unlocked && !checking && scenePhase == .active { unlock() } }
    }

    private var logList: some View {
        List {
            if let notice = store.notice {
                Section { Text(notice).font(.footnote) }
            }
            Section {
                if store.entries.isEmpty {
                    Text("Nothing logged yet, master.").foregroundStyle(.secondary)
                }
                ForEach(store.entries) { entry in row(entry) }
            } footer: {
                Text("Only the time, what was done and how it ended are kept. Never what you said or wrote.")
            }
            if !store.entries.isEmpty {
                Section {
                    Button("Clear log", role: .destructive) { confirmClear = true }
                        .accessibilityHint("Asks you to confirm first")
                }
            }
        }
        .onAppear { store.refresh() }
    }

    private func row(_ e: ActionLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(ActionLog.toolName(e.tool)).bold()
                Spacer()
                Text(e.outcome.rawValue)
                    .font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(color(e.outcome).opacity(0.18), in: Capsule())
                    .foregroundStyle(color(e.outcome))
            }
            Text(ActionLog.reason(e.code)).font(.footnote).foregroundStyle(.secondary)
            HStack {
                Text(e.time.formatted(date: .abbreviated, time: .shortened))
                if let cost = e.cost { Spacer(); Text(String(format: "$%.4f", cost)) }
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func color(_ o: ActionOutcome) -> Color {
        switch o {
        case .done: return .green
        case .opened: return .blue
        case .blockedByUltron: return .red
        case .waited: return .orange
        case .declined: return .gray
        case .failed: return .purple
        }
    }

    private func unlock() {
        checking = true
        failedToUnlock = false
        Task {
            let ok = await Assistant.shared.ownerConfirms("Show Alfred's action log")
            checking = false
            if ok { unlocked = true } else { failedToUnlock = true }
        }
    }
}
