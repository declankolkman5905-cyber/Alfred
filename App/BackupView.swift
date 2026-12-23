import SwiftUI
import UniformTypeIdentifiers

/// The locked file on its way to the iOS file sheet. It is held in memory, so Alfred makes no temporary copy of it.
struct BackupDocument: FileDocument {
    static let type = UTType("com.myjarvis.app.backup") ?? UTType(filenameExtension: Backup.fileExtension) ?? .data
    static let readableContentTypes = [type]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

@MainActor
final class BackupModel: ObservableObject {
    @Published private(set) var busy = false
    @Published var note = ""
    /// A chosen backup, still locked.
    @Published private(set) var locked: Data?
    /// Opened and checked; nothing of it is written yet.
    @Published private(set) var opened: BackupContents?
    @Published private(set) var earlier = Backup.earlierDate
    private let confirm: (String) async -> Bool
    private static let notYou = "I could not confirm it was you, master. Set a passcode on this iPhone if you haven't, then try again."

    init(opened: BackupContents? = nil, confirm: @escaping (String) async -> Bool = { await Assistant.shared.ownerConfirms($0) }) {
        self.confirm = confirm
        self.opened = opened
    }

    private func working<T>(_ body: () async throws -> T) async -> T? {
        guard !busy else { return nil }
        (busy, note) = (true, "")
        defer { busy = false }
        do { return try await body() } catch {
            note = (error as? BackupError ?? .notSaved).localizedDescription
            return nil
        }
    }

    /// The file to save, once the owner has shown it is them.
    func make(password: String, again: String, home: Bool) async -> Data? {
        if let problem = Backup.problem(password, again) { note = problem; return nil }
        return await working { () -> Data? in
            guard await confirm("Make a backup of what Alfred knows") else { note = Self.notYou; return nil }
            let made = try await Backup.make(password: password, home: home)
            if let n = made.contents.skipped, n > 0 { note = "\(n) \(n == 1 ? "file" : "files") could not be read, master, and \(n == 1 ? "is" : "are") not in this backup." }
            return made.file
        } ?? nil
    }

    /// `old`: from the folder or files of an older Alfred, which have no password.
    func choose(_ urls: [URL], old: Bool) async {
        close()
        guard let url = urls.first else { return }
        let service = Settings.shared.provider
        await working {
            if old {
                var parts: [BackupContents] = []
                for u in urls { parts.append(try await Self.reading(u) { try Backup.oldPart($0, service: service) }) }
                opened = try Backup.old(joining: parts)
            } else {
                locked = try await Self.reading(url) { try Backup.locked($0) }
            }
        }
    }

    /// With leave to read what the owner chose, away from the main thread; iCloud Drive may have to fetch it first.
    private static func reading<T: Sendable>(_ url: URL, _ read: @escaping @Sendable (URL) throws -> T) async throws -> T {
        try await Task.detached {
            let allowed = url.startAccessingSecurityScopedResource()
            defer { if allowed { url.stopAccessingSecurityScopedResource() } }
            var problem: NSError?, result: Result<T, Error>?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { u in result = Result { try read(u) } }
            guard let result else { throw BackupError.inCloud }
            return try result.get()
        }.value
    }

    func open(password: String) async {
        guard let file = locked else { return }
        await working {
            opened = try await Task.detached { try Backup.open(file, password: password) }.value
            locked = nil
        }
    }

    func restore(replace: Bool) async {
        guard let c = opened else { return }
        await working {
            guard await confirm(replace ? "Replace what Alfred knows" : "Add to what Alfred knows") else { note = Self.notYou; return }
            let left = try await Backup.restore(c, replace: replace)
            opened = nil
            note = "Done, master." + (left == 0 ? "" : " I left out \(left): no room, a name already taken, or notes here that I can't read.")
            await settled()
        }
        earlier = Backup.earlierDate
    }

    func putBack() async {
        await working {
            guard await confirm("Put back what Alfred knew before") else { note = Self.notYou; return }
            try await Backup.putBack()
            note = "Everything is as it was before, master."
            await settled()
        }
        earlier = Backup.earlierDate
    }

    private func settled() async {
        if Settings.shared.briefingOn { await Assistant.shared.scheduleBriefing() }   // its time may have changed
    }

    func forgetEarlier() { Backup.forgetEarlier(); earlier = Backup.earlierDate }
    func close() { locked = nil; opened = nil; note = "" }
}

/// Settings, Backup and restore.
struct BackupView: View {
    @StateObject private var model = BackupModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var password = ""
    @State private var again = ""
    @State private var withHome = false
    @State private var file: BackupDocument?
    @State private var saving = false
    @State private var opening = ""
    @State private var choosing = false
    @State private var choosingOld = false
    @State private var askReplace = false
    @State private var askPutBack = false
    @State private var askForget = false

    var body: some View {
        Form {
            if model.busy || !model.note.isEmpty {
                Section {
                    if model.busy { HStack(spacing: 12) { ProgressView(); Text("One moment, master…") } }
                    if !model.note.isEmpty { Text(model.note) }
                }
            }
            if let c = model.opened { inside(c) } else if model.locked != nil { unlock } else { make; bring }
            if let date = model.earlier, model.opened == nil, model.locked == nil { putBack(date) }
        }
        .disabled(model.busy)
        .eveningPage()
        .navigationTitle("Backup and restore")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { (password, again, opening) = ("", "", "") }
        }
        .onChange(of: model.note) { _, note in
            if !note.isEmpty { UIAccessibility.post(notification: .announcement, argument: note) }
        }
        .fileExporter(isPresented: $saving, document: file, contentType: BackupDocument.type, defaultFilename: Backup.fileName()) { result in
            // A note about files left out of it stays.
            if case .success = result { model.note = "Saved, master. Please keep the password somewhere safe." + (model.note.isEmpty ? "" : " " + model.note) } else { model.note = "It was not saved, master." }
        }
        .onChange(of: saving) { _, open in if !open { file = nil } }
    }

    private var make: some View {
        Section {
            SecureField("Password, at least \(Backup.minPassword) characters", text: $password)
            SecureField("The same password again", text: $again)
            Toggle("Include my home city and home point", isOn: $withHome)
            Button("Make a backup") {
                Task {
                    guard let data = await model.make(password: password, again: again, home: withHome) else { return }
                    (password, again) = ("", "")
                    file = BackupDocument(data: data)
                    saving = true
                }
            }
            .disabled(password.isEmpty || again.isEmpty)
            .accessibilityHint("Asks for Face ID, then where to save the file")
        } header: {
            Text("Make a backup")
        } footer: {
            Text("One locked file with your memories, chats, notes, reports, agents, action log and most settings. Never your keys or what was spent. If you forget the password, nobody can open the file, not even me.")
        }
    }

    private var bring: some View {
        Group {
            Section {
                Button("Choose a backup") { choosing = true }
                    .fileImporter(isPresented: $choosing, allowedContentTypes: [BackupDocument.type, .data]) { chosen($0.map { [$0] }, old: false) }
            } header: {
                Text("Restore")
            } footer: {
                Text("You see what is inside before anything changes.")
            }
            Section {
                Button("Bring over from the old Alfred") { choosingOld = true }
                    .accessibilityHint("Lets you choose the old Alfred's folder")
                    .fileImporter(isPresented: $choosingOld, allowedContentTypes: [.folder, .json, UTType(filenameExtension: "md") ?? .plainText],
                                  allowsMultipleSelection: true) { chosen($0, old: true) }
            } footer: {
                Text("Only if an older Alfred is still on this iPhone as a separate app. Choose On My iPhone, then its Alfred folder. If iOS won't let you, choose memory.json and history.json inside it, both at once. Its settings can't come along.")
            }
        }
    }

    private func chosen(_ result: Result<[URL], Error>, old: Bool) {
        guard case .success(let urls) = result else { return }
        Task { await model.choose(urls, old: old) }
    }

    private var unlock: some View {
        Section {
            SecureField("Password of this backup", text: $opening)
            Button("Open it") {
                Task {
                    await model.open(password: opening)
                    opening = ""
                }
            }
            .disabled(opening.isEmpty)
            Button("Cancel", role: .cancel) { opening = ""; model.close() }
        } header: {
            Text("Restore")
        } footer: {
            Text("Nothing changes yet.")
        }
    }

    private func inside(_ c: BackupContents) -> some View {
        Group {
            Section {
                if c.settings != nil { LabeledContent("Made", value: c.made.formatted(date: .abbreviated, time: .shortened)) }
                ForEach(c.counts, id: \.0) { LabeledContent($0.0, value: "\($0.1)") }
                if c.home != nil { LabeledContent("Home", value: "Yes") }
                if let n = c.skipped, n > 0 { LabeledContent("Files that couldn't be read", value: "\(n)") }
            } header: {
                Text("What is inside")
            }
            Section {
                Button("Add to what is here") { Task { await model.restore(replace: false) } }
                Button("Replace what is here", role: .destructive) { askReplace = true }
                    .confirmationDialog("Replace what I know with this, master?", isPresented: $askReplace, titleVisibility: .visible) {
                        Button("Replace", role: .destructive) { Task { await model.restore(replace: true) } }
                        Button("Keep what is here", role: .cancel) {}
                    } message: {
                        Text("You can put it back once.")
                    }
                Button("Cancel", role: .cancel) { model.close() }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Adding keeps your present settings. Replacing changes only the kinds of things listed above, and takes the settings too if there are any. What I may hear, see, send or spend always stays as it is on this iPhone, and the action log only gains lines.")
                    let old = Self.tooOld(c, days: Settings.shared.keepDays)
                    if !old.isEmpty { Text(old) }
                }
            }
        }
    }

    /// What "Keep conversations for" will remove again right after a restore; empty when nothing.
    nonisolated static func tooOld(_ c: BackupContents, days: Int, now: Date = Date()) -> String {
        let days = Forgetting.days(days)
        guard days > 0 else { return "" }
        let oldest = now.addingTimeInterval(-Double(days) * 86400)
        let turns = (c.turns ?? []).filter { $0.date < oldest }.count
        // A summary with no date is of unknown age, so it goes too (Forgetting.expired).
        let summaries = (c.diary ?? []).filter { d in d.from.map { $0 < oldest } ?? true }.count
        let gone = [(turns, "older exchange", "older exchanges"), (summaries, "older or undated summary", "older or undated summaries")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.0 == 1 ? $0.1 : $0.2)" }.joined(separator: " and ")
        return gone.isEmpty ? "" : "You keep conversations for \(days == 365 ? "1 year" : "\(days) days"), so \(gone) in this file will not stay."
    }

    private func putBack(_ date: Date) -> some View {
        Section {
            Button("Put back what was here before") { askPutBack = true }
                .confirmationDialog("Put everything back as it was, master?", isPresented: $askPutBack, titleVisibility: .visible) {
                    Button("Put it back", role: .destructive) { Task { await model.putBack() } }
                    Button("Leave it", role: .cancel) {}
                } message: {
                    Text("What was changed or added there since then goes away.")
                }
            Button("Delete that earlier copy", role: .destructive) { askForget = true }
                .confirmationDialog("Delete the earlier copy, master?", isPresented: $askForget, titleVisibility: .visible) {
                    Button("Delete it", role: .destructive) { model.forgetEarlier() }
                    Button("Keep it", role: .cancel) {}
                } message: {
                    Text("It can't be put back after that.")
                }
        } header: {
            Text("Before the last restore")
        } footer: {
            Text("From \(date.formatted(date: .abbreviated, time: .shortened)). It works once. Memories you erase later are still in this copy until you delete it.")
        }
    }
}
