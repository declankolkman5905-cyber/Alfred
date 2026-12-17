import SwiftUI
import Contacts
import Photos

struct MemoryView: View {
    @ObservedObject private var mem = MemoryStore.shared
    @State private var newFact = ""
    @State private var confirmClear = false

    var body: some View {
        let facts = Array(mem.facts.reversed())
        NavigationStack {
            List {
                Section("Teach me something") {
                    HStack {
                        TextField("e.g. My sister Maya's birthday is March 3", text: $newFact)
                        Button("Save") { _ = mem.remember(newFact); newFact = "" }
                            .disabled(newFact.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section("What I remember (\(facts.count))") {
                    if facts.isEmpty { Text("Nothing yet. Tell me things and I'll keep them.").foregroundStyle(.secondary) }
                    ForEach(facts) { f in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.text)
                            Text(f.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { facts[$0].id }
                        mem.facts.removeAll { ids.contains($0.id) }
                        mem.save()
                    }
                }
                if !mem.diary.isEmpty {
                    Section("Past conversation summaries") {
                        ForEach(mem.diary.reversed()) { d in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.period).font(.caption).foregroundStyle(.secondary)
                                Text(d.text)
                            }
                        }
                    }
                }
                Section {
                    Button("Clear conversation history") { mem.clearHistory() }
                    Button("Erase all memories", role: .destructive) { confirmClear = true }
                } footer: {
                    Text("Memory, notes, reports and agents are plain files in the Files app › On My iPhone › Jarvis.")
                }
            }
            .navigationTitle("Memory")
            .confirmationDialog("Erase everything I remember?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Erase all memories", role: .destructive) { mem.clearAll() }
            }
        }
    }
}

struct ReportsView: View {
    @State private var files: [URL] = []
    @State private var agents: [CustomAgents.Def] = []

    var body: some View {
        NavigationStack {
            List {
                Section("Research reports") {
                    if files.isEmpty { Text("None yet. Try: “Research the best electric SUVs under $50k.”").foregroundStyle(.secondary) }
                    ForEach(files, id: \.self) { u in
                        NavigationLink(u.deletingPathExtension().lastPathComponent) { ReportDetail(url: u) }
                    }
                    .onDelete { offsets in
                        for i in offsets { try? FileManager.default.removeItem(at: files[i]) }
                        reload()
                    }
                }
                Section {
                    ForEach(agents, id: \.name) { ag in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ag.name).bold()
                            Text(ag.instructions).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                    }
                } header: {
                    Text("Custom agents")
                } footer: {
                    Text("Add your own: create a .md file in Files › On My iPhone › Jarvis › Agents with name, tools and max_steps at the top. Then say “Ask the Researcher agent to…”.")
                }
            }
            .navigationTitle("Reports & Agents")
            .onAppear { reload() }
            .refreshable { reload() }
        }
    }

    private func reload() {
        let dir = Files.dir("Reports")
        files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "md" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        agents = CustomAgents.all()
    }
}

struct ReportDetail: View {
    let url: URL
    var body: some View {
        let raw = Files.text(url)
        let attr = (try? AttributedString(markdown: raw, options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(raw)
        ScrollView {
            Text(attr).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle(url.deletingPathExtension().lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: url) }
    }
}

struct SettingsView: View {
    @ObservedObject private var s = Settings.shared
    @State private var keyDraft = ""
    @State private var keyNote = ""
    @State private var helperName = ""
    @State private var helperAbout = ""
    @State private var testResult = ""
    @State private var testing = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity") {
                    TextField("Assistant name", text: $s.name)
                    TextField("Wake words, comma separated", text: $s.wakeWords)
                        .textInputAutocapitalization(.never)
                    TextField("What it calls you (e.g. your name, or sir)", text: $s.callMe)
                    TextField("Personality", text: $s.personality, axis: .vertical).lineLimit(2...6)
                }

                Section {
                    Picker("Provider", selection: $s.providerRaw) {
                        ForEach(Provider.allCases) { p in Text(p.label).tag(p.rawValue) }
                    }
                    SecureField(s.apiKey.isEmpty ? "Paste API key" : "Key saved. Paste to replace", text: $keyDraft)
                    Button("Save key") {
                        Keychain.set("key." + s.providerRaw, keyDraft)
                        keyDraft = ""
                        keyNote = s.apiKey.isEmpty ? "Key removed." : "Key saved."
                    }
                    TextField("Model (blank = \(s.provider.models.first ?? "required"))", text: $s.model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if s.provider == .custom {
                        TextField("Server address, e.g. http://192.168.1.20:11434/v1", text: $s.baseURL)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                } header: {
                    Text("AI brain")
                } footer: {
                    Text(keyNote.isEmpty ? s.provider.keyHelp : keyNote)
                }

                Section("Voice") {
                    Toggle("Always listen for wake words", isOn: $s.alwaysListen)
                        .onChange(of: s.alwaysListen) { _, on in
                            if on { Assistant.shared.voice.start() } else { Assistant.shared.voice.stop() }
                        }
                    Toggle("Keep listening after questions", isOn: $s.followUp)
                    Picker("Voice", selection: $s.voiceID) {
                        Text("Automatic (British English)").tag("")
                        ForEach(VoiceEngine.voices, id: \.identifier) { v in
                            Text("\(v.name) · \(v.language)\(v.quality == .premium ? " · premium" : v.quality == .enhanced ? " · enhanced" : "")").tag(v.identifier)
                        }
                    }
                    HStack {
                        Text("Speed")
                        Slider(value: $s.speechRate, in: 0.35...0.65)
                    }
                    TextField("Speech language (e.g. en-US)", text: $s.language).textInputAutocapitalization(.never)
                    Button("Preview voice") { Assistant.shared.voice.speak("Good evening. All systems are online, and I'm at your service.") }
                }

                Section {
                    Picker("Looking at the screen", selection: $s.screenMode) {
                        Text("When you mention it").tag("auto")
                        Text("Every request").tag("always")
                        Text("Never").tag("never")
                    }
                } header: {
                    Text("Screen")
                } footer: {
                    Text("For live screen vision, tap Screen on the main tab and choose Jarvis Screen. Without it, Jarvis uses your latest screenshot.")
                }

                Section("Routines & places") {
                    Toggle("Morning briefing", isOn: $s.briefingOn)
                        .onChange(of: s.briefingOn) { _, _ in Task { await Assistant.shared.scheduleBriefing() } }
                    Stepper("Briefing at \(s.briefingHour):00", value: $s.briefingHour, in: 4...11)
                        .onChange(of: s.briefingHour) { _, _ in Task { await Assistant.shared.scheduleBriefing() } }
                    TextField("News topics for briefings", text: $s.newsTopics)
                    TextField("Home city (used if location is off)", text: $s.homeCity)
                    Picker("Units", selection: $s.units) {
                        Text("Automatic").tag("auto")
                        Text("Metric").tag("metric")
                        Text("Imperial").tag("imperial")
                    }
                }

                Section {
                    ForEach(s.helpers) { h in
                        VStack(alignment: .leading) {
                            Text(h.name).bold()
                            Text(h.about).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { s.helpers.remove(atOffsets: $0) }
                    TextField("Shortcut name (exactly as in Shortcuts)", text: $helperName)
                    TextField("What it does / input it expects", text: $helperAbout)
                    Button("Add helper") {
                        s.helpers.append(Helper(name: helperName.trimmingCharacters(in: .whitespaces), about: helperAbout))
                        helperName = ""
                        helperAbout = ""
                    }
                    .disabled(helperName.trimmingCharacters(in: .whitespaces).isEmpty)
                } header: {
                    Text("Helper shortcuts (plugins)")
                } footer: {
                    Text("Jarvis can run these Shortcuts for you, e.g. a \"Jarvis Alarm\" shortcut with a Create Alarm action, or HomeKit scenes.")
                }

                Section("Diagnostics") {
                    Button("Grant all permissions") { grantAll() }
                    Button(testing ? "Testing…" : "Run self-test") {
                        testing = true
                        Task {
                            testResult = await Assistant.shared.selfTest()
                            testing = false
                        }
                    }
                    .disabled(testing)
                    if !testResult.isEmpty { Text(testResult).font(.footnote) }
                }
            }
            .navigationTitle("Settings")
        }
    }

    private func grantAll() {
        LocationService.shared.requestPermission()
        Task {
            _ = try? await CNContactStore().requestAccess(for: .contacts)
            _ = await CalendarService.eventsOK()
            _ = await CalendarService.remindersOK()
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            await Notify.requestPermission()
            VoiceEngine.requestPermissions { ok in
                Assistant.shared.micReady = ok
                if ok && Settings.shared.alwaysListen { Assistant.shared.voice.start() }
            }
        }
    }
}
