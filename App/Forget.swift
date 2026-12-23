import SwiftUI

/// What one deletion takes: shown to the owner first, then exactly this goes.
struct Forgettable {
    var turns: [Turn] = [], diary: [Diary] = [], facts: [Fact] = [], kept: [KeptQuestion] = []
    var isEmpty: Bool { turns.isEmpty && diary.isEmpty && facts.isEmpty && kept.isEmpty }
    var listed: String {
        func short(_ s: String) -> String { s.count > 120 ? s.prefix(120) + "…" : s }
        return (facts.map { "Memory: " + short($0.text) } + turns.map { "You: " + short($0.u) }
            + diary.map { "Summary of \($0.period): " + short($0.text) } + kept.map { "Kept question: " + short($0.text) })
            .map { "- " + $0 }.joined(separator: "\n")
    }
}

/// Deleting and keeping what Alfred knows. A summary can't be edited, so one that may hold a deleted word goes whole.
@MainActor enum Forgetting {
    nonisolated static let choices = [(0, "Until I delete them"), (7, "7 days"), (30, "30 days"), (365, "1 year")]
    /// Anything unknown keeps everything.
    nonisolated static func days(_ stored: Int) -> Int { [7, 30, 365].contains(stored) ? stored : 0 }
    nonisolated static let copies = "A put-back copy, an exported backup or a damaged file set aside may still hold these words."
    nonisolated static let locked = "Please unlock your iPhone first, master."

    private static var store: MemoryStore { MemoryStore.shared }

    /// Summaries made before they carried dates are older than every exchange still kept, so they can't cover one.
    private static func covering(_ turns: [Turn]) -> [Diary] {
        store.diary.filter { d in
            guard let from = d.from, let to = d.to else { return false }
            return turns.contains { $0.date >= from && $0.date <= to }
        }
    }

    static func exchanges(_ turns: [Turn]) -> Forgettable {
        Forgettable(turns: turns, diary: covering(turns), kept: KeptQuestions.shared.items.filter { k in turns.contains { $0.u == k.text } })
    }

    static func day(_ date: Date, calendar: Calendar = .current) -> Forgettable {
        var plan = exchanges(store.turns.filter { calendar.isDate($0.date, inSameDayAs: date) })
        let start = calendar.startOfDay(for: date), end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        plan.diary = store.diary.filter { d in
            guard let from = d.from, let to = d.to else { return false }
            return from < end && to >= start
        }
        return plan
    }

    static func about(_ words: String) -> Forgettable {
        let q = words.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard q.count >= 3, !["everything", "all memories"].contains(q) else { return Forgettable() }
        func hit(_ s: String) -> Bool { s.lowercased().contains(q) || TextTools.overlap(q, s) >= 0.6 }
        var plan = exchanges(store.turns.filter { hit($0.u) || hit($0.a) })
        let covered = Set(plan.diary.map(\.id))
        plan.diary += store.diary.filter { !covered.contains($0.id) && hit($0.text) }
        plan.facts = store.matches(q)
        let kept = Set(plan.kept.map(\.id))
        plan.kept += KeptQuestions.shared.items.filter { !kept.contains($0.id) && hit($0.text) }
        return plan
    }

    /// False when the files can't be opened now; then nothing is changed.
    @discardableResult
    static func delete(_ plan: Forgettable) -> Bool {
        guard store.remove(plan) else { return false }
        if !plan.kept.isEmpty { KeptQuestions.shared.remove(Set(plan.kept.map(\.id))) }
        UndoStack.shared.forgetMemories()   // "what can you undo" would still say them
        // The words on Alfred's own screen.
        Assistant.shared.log.removeAll { line in
            plan.turns.contains { String(line.text.prefix(800)) == $0.u || String(line.text.prefix(1500)) == $0.a }
        }
        return true
    }

    /// Exactly the chosen time old is still kept. A clock set back only keeps things longer.
    static func expired(days: Int, now: Date) -> Forgettable {
        guard Self.days(days) > 0 else { return Forgettable() }
        let oldest = now.addingTimeInterval(-Double(days) * 86400)
        // A summary with no date is of unknown age, so it goes too.
        return Forgettable(turns: store.turns.filter { $0.date < oldest },
                           diary: store.diary.filter { d in d.from.map { $0 < oldest } ?? true })
    }

    /// At start, on return and before each request, so nothing too old is ever sent along.
    static func expire(now: Date = Date()) {
        store.refresh()
        KeptQuestions.shared.refresh()
        let gone = expired(days: Settings.shared.keepDays, now: now)
        if !gone.isEmpty { delete(gone) }
        removeOldDamagedHistory(now: now)
    }

    /// A set-aside history is never rewritten, so once it was last changed before the limit, all in it is too old.
    private static func removeOldDamagedHistory(now: Date) {
        let days = Self.days(Settings.shared.keepDays), url = Files.root.appendingPathComponent("history.damaged.json")
        guard days > 0, let changed = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
              changed < now.addingTimeInterval(-Double(days) * 86400) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// A memory swiped away: the same way as every other deletion.
    static func swiped(_ facts: [Fact]) { delete(Forgettable(facts: facts)) }

    // MARK: by voice

    enum Request: Equatable { case list, today, about(String) }

    /// `t` as Assistant.nameless() leaves it. Only whole sentences.
    nonisolated static func request(_ t: String) -> Request? {
        let s = t.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .?!"))
        func first(_ pattern: String) -> [String]? { OfflineParser.matches(pattern, s) }
        if first("(?:what do you (?:remember|know) about me|what have you remembered about me)") != nil { return .list }
        let verb = "(?:forget|delete|erase)"
        if first("\(verb) (?:today'?s (?:conversation|conversations|chat|chats)|(?:our |the )?(?:conversation|chat) (?:from |of )?today)") != nil { return .today }
        if let m = first("\(verb) (?:what|everything|all) (?:that )?i(?:'ve| have)? (?:said|told you) about (.+)"), let what = m.last { return .about(what) }
        return nil
    }

    static func heard(_ words: String) async -> String? {
        guard let request = request(words) else { return nil }
        if DeviceLock.isLocked { return DeviceLock.line }
        store.refresh()
        let plan: Forgettable, title: String
        switch request {
        case .list: return await list()
        case .today: (plan, title) = (day(Date()), "Forget today's conversation?")
        case .about(let what): (plan, title) = (about(what), "Forget what you said about this?")
        }
        guard !plan.isEmpty else { return "I found nothing of that kind to forget, master." }
        let a = Assistant.shared
        guard a.canShowPrompt else { return "I need you to open Alfred to approve that, master." }
        // Never by a spoken yes: what goes must be seen.
        let trips = a.backgroundCount
        let yes = await a.requestConsent(title: title, message: "\(plan.listed)\n\n\(copies) Notes and reports are not touched.",
                                         approveTitle: "Forget", phase: .approving)
        var left = false
        if !yes { left = await a.leftScreen(since: trips) }   // leaving Alfred is not a no
        ActionLogStore.shared.record(tool: "forget", outcome: yes ? .done : left ? .waited : .declined,
                                     code: yes ? "ok" : left ? "needs_approval" : "consent_denied")
        guard yes else { return left ? "I need you to open Alfred to approve that, master." : "I have kept it, master." }
        return delete(plan) ? "Forgotten, master." : locked
    }

    private static func list() async -> String {
        if Settings.shared.approvalMode != "smart" {
            guard await Assistant.shared.requestConsent(title: "Read your memories aloud?", message: "Alfred will list what he has saved about you. " + Words.staysHere("It stays on this iPhone."),
                                                        spokenYes: true) else { return "Very good, master. I'll leave them be." }
        }
        if store.memoryUnread { return locked }
        let facts = store.facts.suffix(5).reversed().map { String($0.text.prefix(100)) }
        let more = store.facts.count - facts.count
        let first = facts.isEmpty ? "I have no saved memories about you, master."
            : "I remember, master: \(facts.joined(separator: "; "))\(more > 0 ? "; and \(more) more" : "")."
        return "\(first) I also keep \(store.turns.count) exchanges and \(store.diary.count) summaries. The Memory screen shows them."
    }

    // MARK: everything

    static let everything = ["Saved memories", "Past conversations and their summaries", "Research reports", "Your notes", "Kept questions",
                             "Today's usage counters", "The action log", "Screen pictures and saved voice lines", "My running timers and alarms",
                             "The put-back copy from a restore", "What I call you, your home city and home point"]

    /// What was spent stays, or erasing would lift the spending limit.
    static func erase(keys: Bool, confirm: () async -> Bool = { await Assistant.shared.ownerConfirms("Erase everything Alfred knows about you") }) async -> String {
        guard await confirm() else { return "I couldn't confirm it was you, master, so nothing was erased." }
        let a = Assistant.shared, s = Settings.shared, fm = FileManager.default
        a.cancelCurrent()
        for job in a.jobs { job.task?.cancel() }
        (a.jobs, a.log, a.pendingPhoto) = ([], [], nil)
        Tutor.shared.end()
        UndoStack.shared.clear()
        a.forgetWhatWasDone()
        for timer in OfflineTimers.running() + OfflineTimers.alarms() { await OfflineTimers.cancel(timer) }
        OfflineTimers.forgetAll()
        Backup.forgetEarlier()
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ultron")
        var gone = ["memory.json", "history.json", "kept.json", "Jarvis Notes.md", "Reports"].map { Files.root.appendingPathComponent($0) }
        gone += [Backup.work, fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("lines"), CrashReports.shared.file]
        func files(_ folder: URL) -> [URL] { (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] }
        gone += files(Files.root).filter { $0.lastPathComponent.contains(".damaged.") }
        gone += files(support).filter { $0.lastPathComponent.hasPrefix("action-log-damaged") }
        gone += files(fm.temporaryDirectory).filter { $0.pathExtension == Backup.fileExtension }
        var failed = false
        for u in gone where fm.fileExists(atPath: u.path) {
            do { try fm.removeItem(at: u) } catch { failed = true }
        }
        store.reload()
        KeptQuestions.shared.reload()
        _ = Files.dir("Reports")
        ActionLogStore.shared.clear()
        UsageToday.shared.erase()
        if let shared = SharedScreen.container { ShareFolder(url: shared).removePictures() }
        if s.arrivalBriefOn { ArrivalBriefManager.shared.setToggle(false) }
        (s.callMe, s.homeCity, s.hasHomeLocation) = ("", "", false)
        Keychain.set("home", "")
        if keys {
            for account in Set(Provider.allCases.map { "key." + $0.rawValue } + CloudProvider.allCases.map(\.keyAccount)) { Keychain.set(account, "") }
        }
        return failed ? "Some of it would not go, master. Please unlock your iPhone and try again." : "It is all erased, master."
    }
}

// MARK: - Screens

struct PastConversationsView: View {
    @ObservedObject private var mem = MemoryStore.shared
    @ObservedObject private var s = Settings.shared
    @State private var asking: Forgettable?
    @State private var shorter: Int?

    private var days: [Date] {
        let c = Calendar.current
        return Set(mem.turns.map { c.startOfDay(for: $0.date) } + mem.diary.compactMap { $0.to.map(c.startOfDay) }).sorted(by: >)
    }

    var body: some View {
        List {
            Section {
                Picker("Keep conversations for", selection: Binding(get: { s.keepDays }, set: { keep($0) })) {
                    ForEach(Forgetting.choices, id: \.0) { Text($0.1).tag($0.0) }
                }
            } footer: {
                Text("Older exchanges and their summaries are deleted. \(Forgetting.copies)")
            }
            Section("By day") {
                if days.isEmpty { Text("Nothing yet, master.").foregroundStyle(.secondary) }
                ForEach(days, id: \.self) { day in
                    NavigationLink { DayView(day: day) } label: {
                        Text(day.formatted(date: .long, time: .omitted)).frame(minHeight: 44)
                    }
                    .swipeActions(allowsFullSwipe: false) { Button("Delete day") { asking = Forgetting.day(day) }.tint(.red) }
                }
            }
            let undated = mem.diary.filter { $0.to == nil }
            if !undated.isEmpty {
                Section("Older summaries") {
                    ForEach(undated) { d in
                        SummaryRow(summary: d).swipeActions(allowsFullSwipe: false) {
                            Button("Delete") { asking = Forgettable(diary: [d]) }.tint(.red)
                        }
                    }
                }
            }
        }
        .eveningPage()
        .navigationTitle("Past conversations")
        .onAppear { mem.refresh() }
        .forgetting($asking)
        .confirmationDialog("Delete what is older, master?", isPresented: Binding(get: { shorter != nil }, set: { if !$0 { shorter = nil } }),
                            titleVisibility: .visible, presenting: shorter) { days in
            Button("Delete older", role: .destructive) { s.keepDays = days; Forgetting.expire() }
        } message: { days in
            let gone = Forgetting.expired(days: days, now: Date())
            Text("\(gone.turns.count) exchanges and \(gone.diary.count) summaries go now. \(Forgetting.copies)")
        }
    }

    private func keep(_ days: Int) {
        if Forgetting.expired(days: days, now: Date()).isEmpty { s.keepDays = days } else { shorter = days }
    }
}

private struct DayView: View {
    let day: Date
    @ObservedObject private var mem = MemoryStore.shared
    @State private var asking: Forgettable?

    var body: some View {
        let turns = mem.turns.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }
        List {
            ForEach(Array(turns.enumerated()), id: \.offset) { _, t in
                VStack(alignment: .leading, spacing: 4) {
                    Text(t.date.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    Text("You: " + t.u)
                    Text(t.a).foregroundStyle(.secondary)
                }
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
                .swipeActions(allowsFullSwipe: false) { Button("Delete") { asking = Forgetting.exchanges([t]) }.tint(.red) }
            }
            ForEach(mem.diary.filter { d in d.to.map { Calendar.current.isDate($0, inSameDayAs: day) } ?? false }) { d in
                SummaryRow(summary: d).swipeActions(allowsFullSwipe: false) {
                    Button("Delete") { asking = Forgettable(diary: [d]) }.tint(.red)
                }
            }
        }
        .eveningPage()
        .navigationTitle(day.formatted(date: .abbreviated, time: .omitted))
        .forgetting($asking)
    }
}

private struct SummaryRow: View {
    let summary: Diary
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Summary, " + summary.period).font(.caption).foregroundStyle(.secondary)
            Text(summary.text)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    /// The question before anything goes.
    func forgetting(_ asking: Binding<Forgettable?>) -> some View {
        confirmationDialog("Delete this, master?", isPresented: Binding(get: { asking.wrappedValue != nil }, set: { if !$0 { asking.wrappedValue = nil } }),
                           titleVisibility: .visible, presenting: asking.wrappedValue) { plan in
            Button("Delete", role: .destructive) { Forgetting.delete(plan) }
        } message: { plan in
            Text("\(plan.turns.count) exchanges and \(plan.diary.count) summaries will go. \(Forgetting.copies)")
        }
    }
}

struct EraseEverythingView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var keys = false
    @State private var working = false
    @State private var result = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("This goes for good") {
                    ForEach(Forgetting.everything, id: \.self) { Text($0) }
                }
                Section {
                    Toggle("Also forget my AI and voice keys", isOn: $keys)
                } footer: {
                    Text("What was spent stays, so your limit holds. Your other settings, own agents and routines stay. A backup you exported is not touched.")
                }
                Section {
                    Button(working ? "Erasing…" : "Erase everything", role: .destructive) {
                        working = true
                        Task { result = await Forgetting.erase(keys: keys); working = false }
                    }
                    .frame(minHeight: 44)
                    .disabled(working)
                    .accessibilityHint("Asks for Face ID or your passcode first")
                    if !result.isEmpty { Text(result) }
                }
            }
            .eveningPage()
            .navigationTitle("Erase everything")
            .toolbar { Button("Close") { dismiss() } }
        }
    }
}
