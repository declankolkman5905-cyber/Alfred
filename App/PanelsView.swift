import SwiftUI
import Contacts
import Photos

struct MemoryView: View {
    @ObservedObject private var mem = MemoryStore.shared
    @State private var newFact = ""
    @State private var confirmClear = false
    @State private var clearing = false
    @ObservedObject private var s = Settings.shared
    @State private var erasing = false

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
                    .onDelete { offsets in Forgetting.swiped(offsets.map { facts[$0] }) }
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
                KeptQuestionsSection()
                Section {
                    NavigationLink("Past conversations") { PastConversationsView() }
                    Button("Erase everything Alfred knows about me", role: .destructive) { erasing = true }
                }
                Section {
                    Button("Clear conversation history") { clearing = true }
                        .confirmationDialog("Clear the whole conversation history?", isPresented: $clearing, titleVisibility: .visible) {
                            Button("Clear history", role: .destructive) { mem.clearHistory() }
                        } message: {
                            Text(Words.clearHistory(mem.turns.count))
                        }
                    Button("Erase all memories", role: .destructive) { confirmClear = true }
                } footer: {
                    Text(Words.memoryFooter(sharing: s.shareContextWithAI, voice: s.voiceEngine))
                }
            }
            .eveningPage()
            .navigationTitle("Memory")
            .sheet(isPresented: $erasing, onDismiss: { Assistant.shared.otherSheetClosed() }) {
                EraseEverythingView().onAppear { Assistant.shared.otherSheetOpen = true }
            }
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
                    Text("Add your own: create a .md file in Files › On My iPhone › Alfred › Agents with name, tools and max_steps at the top, between two lines of ---. Then say “Ask the Researcher agent to…”.")
                }
            }
            .eveningPage()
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
        .eveningPage()
        .navigationTitle(url.deletingPathExtension().lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: url) }
    }
}

struct SettingsView: View {
    @ObservedObject private var s = Settings.shared
    @ObservedObject private var arrival = ArrivalBriefManager.shared
    @State private var keyDraft = ""
    @State private var keyNote = ""
    /// The service the key field is for. Entering a key for another one doesn't change which one answers.
    @State private var keyFor = Settings.shared.provider
    @State private var helperName = ""
    @State private var helperAbout = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Assistant name", text: $s.name)
                    TextField("Wake words, comma separated", text: $s.wakeWords)
                        .textInputAutocapitalization(.never)
                    TextField("What it calls you (e.g. your name, or sir)", text: $s.callMe)
                } header: {
                    Text("Identity")
                }

                PersonalitySection()

                Section {
                    Picker("Provider", selection: $s.providerRaw) {
                        // Groq only helps out (ModelChoice.order).
                        ForEach(Provider.allCases.filter { $0 != .groq }) { p in Text(p.label).tag(p.rawValue) }
                    }
                    .onChange(of: s.providerRaw) { _, _ in
                        s.model = ""   // a model name belongs to one service
                        keyFor = s.provider
                    }
                    Picker("Key for", selection: $keyFor) {
                        ForEach(Provider.allCases) { p in Text(p.label).tag(p) }
                    }
                    .onChange(of: keyFor) { _, _ in keyDraft = ""; keyNote = "" }
                    SecureField(Keychain.has("key." + keyFor.rawValue) ? "Key saved. Paste to replace" : "Paste API key", text: $keyDraft)
                    Button("Save key") {
                        Keychain.set("key." + keyFor.rawValue, keyDraft)
                        UsageToday.shared.forgetRests(keyFor)
                        keyDraft = ""
                        let charges = s.freeOnly && !SpendRules.canBeFree(Spending.modelKey(keyFor, keyFor.models.first ?? ""))
                        keyNote = !Keychain.has("key." + keyFor.rawValue) ? "Key removed."
                            : keyFor == .groq ? SecondAI.groqKeySaved()
                            : keyFor == .openrouter && s.secondAI ? "Key saved. Now choose its model under Who answers what, Second free AI."
                            : charges ? "Key saved. It stays unused while “Only free services” is on, under Spending."
                            : "Key saved. Now enter its price under Spending."
                    }
                    if s.provider.choices.count > 1 {
                        Picker("Model", selection: $s.model) {
                            Text("Automatic").tag("")
                            ForEach(s.provider.choices, id: \.self) { Text($0).tag($0) }
                            if !s.model.isEmpty && !s.provider.choices.contains(s.model) { Text(s.model).tag(s.model) }
                        }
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
                    Text(keyNote.isEmpty ? keyFor.keyHelp : keyNote)
                }

                Section {
                    Toggle("Use my other AI services too", isOn: $s.useOtherServices)
                } footer: {
                    Text("The provider above answers your questions. Another one takes part once you have saved its key and its price; Claude and ChatGPT charge for every question, so they also need “Only free services” off, under Spending. Say “ask Claude” or “get a second opinion”. If a service fails, one that costs no more answers and Alfred says so. What Alfred read for you, like your calendar, stays with the service that answered. On Gemini's free tier Google may use what you send to improve its products, and people there may read it.")
                }

                WhoAnswersSection()
                VoiceSettingsSection()
                HandSettingsSection()
                SpendingSection()
                UsageTodaySection()
                SayingsSection()

                Section {
                    Picker("Ask before acting", selection: $s.approvalMode) {
                        Text("Only when it matters").tag("smart")
                        Text("Every time").tag("always")
                    }
                } header: {
                    Text("Privacy & consent")
                } footer: {
                    Text("Only when it matters lets your own everyday requests go straight through, and still asks about anything risky or prompted by something Alfred read.")
                }

                Section {
                    Toggle("Share saved memories and past chats with the AI", isOn: $s.shareContextWithAI)
                        .accessibilityHint("When enabled, Alfred may send saved memories and summaries of past conversations to the AI service that answers.")
                } footer: {
                    Text("On by default. When off, saved memories and past conversations are never sent to an AI service; the conversation you are having now still is, so follow-up questions work.")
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
                    Text("To let Alfred watch, tap Screen on the main tab, choose Alfred Screen, then Start Broadcast (Start Sharing on iOS 27). Or just say “share my screen”. Go to the app you mean, then say his name and “look at my screen”. Asked from inside Alfred, he looks at your screen from just before you opened him. Without sharing he uses your last screenshot, and says so.")
                }

                Section {
                    Toggle("Morning briefing", isOn: $s.briefingOn)
                        .accessibilityLabel("Morning briefing")
                        .accessibilityHint("When enabled, Alfred may read Calendar events and Reminders on this iPhone to prepare the scheduled briefing.")
                        .onChange(of: s.briefingOn) { _, _ in Task { await Assistant.shared.scheduleBriefing() } }
                    HStack {
                        Text("Briefing time")
                        Spacer()
                        Picker("Hour", selection: $s.briefingHour) {
                            ForEach(4..<12, id: \.self) { h in
                                Text(String(format: "%02d", h)).tag(h)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityLabel("Briefing hour")
                        Text(":")
                        Picker("Minute", selection: $s.briefingMinute) {
                            ForEach(0..<60, id: \.self) { m in
                                Text(String(format: "%02d", m)).tag(m)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityLabel("Briefing minute")
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(String(format: "Briefing time, %02d:%02d", s.briefingHour, s.briefingMinute))
                    .onChange(of: s.briefingHour) { _, _ in Task { await Assistant.shared.scheduleBriefing() } }
                    .onChange(of: s.briefingMinute) { _, _ in Task { await Assistant.shared.scheduleBriefing() } }
                    TextField("News topics for briefings", text: $s.newsTopics)
                    NavigationLink("Routines") { RoutinesView() }
                    TextField("Home city (used if location is off)", text: $s.homeCity)
                    Picker("Units", selection: $s.units) {
                        Text("Automatic").tag("auto")
                        Text("Metric").tag("metric")
                        Text("Imperial").tag("imperial")
                    }
                    Toggle("Arrival brief", isOn: Binding(get: { s.arrivalBriefOn }, set: { arrival.setToggle($0) }))
                        .accessibilityHint("Alfred welcomes you when you get home and offers your agenda. Needs Always location.")
                    Button(s.hasHomeLocation ? "Set home again to where I am now" : "Set home to where I am now") {
                        Task { _ = await arrival.setHomeToCurrentLocation() }
                    }
                    .accessibilityLabel("Set home to where I am now")
                } header: {
                    Text("Routines & places")
                } footer: {
                    Text(arrival.status.isEmpty ? "The arrival brief is off until you switch it on. Your home point stays on this iPhone. " + (s.approvalMode == "smart" ? "Alfred reads your calendar and reminders for it only when you say yes to the brief; the agenda is put together on this iPhone." : "Alfred asks again before he reads your calendar and reminders; the agenda is put together on this iPhone.") : arrival.status)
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
                    Text("Alfred can run these Shortcuts for you, e.g. a \"Jarvis Alarm\" shortcut with a Create Alarm action, or HomeKit scenes.")
                }

                Section { NavigationLink("Backup and restore") { BackupView() } }

                Section("Diagnostics") {
                    if let expiryDate = ButlerReminders.cachedExpirationDate {
                        Text("Signed until \(expiryDate.formatted(.dateTime.year().month().day()))")
                            .accessibilityLabel("Signed until \(expiryDate.formatted(.dateTime.year().month().day()))")
                    } else {
                        Text("Signing date unknown")
                            .accessibilityLabel("Signing date unknown")
                    }
                    NavigationLink("Self-check") { SelfCheckView() }
                    FirstStartRow()
                    NavigationLink("Owner key") { OwnerKeyView() }
                    NavigationLink("Action log") { ActionLogView() }
                    Button("Make a problem note") { Assistant.shared.problemNoteAsked = true }
                        .accessibilityHint("Shows a short report you can read, then share or copy")
                    Button("Grant all permissions") { grantAll() }
                        .accessibilityHint("Lets Alfred use your calendar, reminders, photos, contacts, location and notifications")
                }
            }
            .eveningPage()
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
