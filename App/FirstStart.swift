import SwiftUI
import UIKit
import AVFoundation
import Speech
import UserNotifications
import UltronKit

/// The two permissions the start asks for, behind closures so tests never reach iOS.
struct PermissionAccess {
    enum State { case notAsked, granted, refused }
    var hearing: () -> State
    var askHearing: (@escaping (Bool) -> Void) -> Void
    var notices: () async -> State
    var askNotices: () async -> Void

    /// Reading a state never shows a pop-up.
    static let phone = PermissionAccess(
        hearing: {
            let speech = SFSpeechRecognizer.authorizationStatus(), mic = AVAudioApplication.shared.recordPermission
            if speech == .denied || speech == .restricted || mic == .denied { return .refused }
            return speech == .authorized && mic == .granted ? .granted : .notAsked
        },
        askHearing: { VoiceEngine.requestPermissions($0) },
        notices: {
            switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .notDetermined: return .notAsked
            case .denied: return .refused
            default: return .granted
            }
        },
        askNotices: { _ = await Notify.requestPermission() })
}

/// iOS shows its own questions only over the open app on an unlocked iPhone. Asked at any other time, the answer may not
/// come for hours, and every question after it would wait.
enum PhoneQuestion {
    @MainActor static var canShow: Bool { !DeviceLock.isLocked && UIApplication.shared.applicationState != .background }
    static let later = "iOS still has to ask you about that, master. Unlock your iPhone, open me and ask me again."
}

/// The guide shown at the very first start: which page it is on, and whether the start still waits for it.
@MainActor final class FirstStart: ObservableObject {
    static let shared = FirstStart()
    static let pages = 7
    static let doneKey = "firstStartDone", pageKey = "firstStartPage"
    static let keyPage = URL(string: "https://aistudio.google.com/apikey")!

    /// Nil when the guide is not on screen.
    @Published private(set) var page: Int?
    @Published private(set) var hearing = PermissionAccess.State.notAsked
    @Published private(set) var notices = PermissionAccess.State.notAsked
    @Published private(set) var keySaved = false
    @Published private(set) var keyNote = "" {
        didSet { if !keyNote.isEmpty { announce(keyNote) } }   // VoiceOver does not see a line appear
    }
    var announce: (String) -> Void = { UIAccessibility.post(notification: .announcement, argument: $0) }
    /// The first run is not over: nothing is asked and nothing listens until it is.
    private(set) var waiting = false
    var access = PermissionAccess.phone
    private let defaults: UserDefaults

    /// `readable` is false on a locked iPhone, where saved things can look missing; nothing is decided then.
    init(defaults: UserDefaults = .standard, readable: Bool? = nil, isOld: (() -> Bool)? = nil) {
        self.defaults = defaults
        var done = defaults.object(forKey: Self.doneKey) as? Bool
        if done == nil && readable ?? UIApplication.shared.isProtectedDataAvailable {
            done = isOld?() ?? Self.hasOldData(defaults)
            defaults.set(done, forKey: Self.doneKey)
        }
        waiting = done == false
        let saved = (defaults.object(forKey: Self.pageKey) as? Int).map(Self.inRange)
        page = waiting ? saved ?? 0 : saved
    }

    private static func inRange(_ p: Int) -> Int { (0..<pages).contains(p) ? p : 0 }

    /// Settings an earlier version could have written.
    static let settingKeys = ["name", "wakeWords", "callMe", "provider", "model", "useOtherServices", "freeOnly", "baseURL",
                              "personality", Manner.key, "voiceID", "speechRate", "voiceEngine", "showNoveltyVoices",
                              "personalVoiceID", "openAIVoice", "geminiVoice", "elevenLabsVoice", "blandVoice", "alwaysListen",
                              "followUp", "teaGreeting", "shareContextWithAI", "approvalMode", "screenMode", "units", "homeCity",
                              "newsTopics", "briefingOn", "briefingHour", "briefingMinute", "arrivalBriefOn", "hasHomeLocation",
                              "language", "helpers", "lastBriefing", "showAllVoiceLanguages", "alfred.signing.warnedExpiry"]

    /// Anything an earlier version left behind. Every version has made the Agents folder when it started.
    static func hasOldData(_ d: UserDefaults, folder: URL = Files.root, hasKey: (String) -> Bool = Keychain.has) -> Bool {
        if settingKeys.contains(where: { d.object(forKey: $0) != nil }) { return true }
        let accounts = Provider.allCases.map { "key." + $0.rawValue } + CloudProvider.allCases.map(\.keyAccount) + ["home"]
        if accounts.contains(where: hasKey) { return true }
        return ["memory.json", "history.json", "Jarvis Notes.md", "Agents", "Reports"]
            .contains { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }

    // MARK: moving through it

    private func go(_ p: Int) {
        page = p
        keyNote = ""
        defaults.set(p, forKey: Self.pageKey)
    }
    func next() {
        guard let p = page else { return }
        if p + 1 < Self.pages { go(p + 1) } else { close() }
    }
    func back() {
        if let p = page, p > 0 { go(p - 1) }
    }
    func showAgain() { go(0) }

    /// "Later" on any page and "Finish" on the last one. Nothing is asked for on the way out.
    func close() {
        guard page != nil else { return }
        page = nil
        keyNote = ""
        defaults.removeObject(forKey: Self.pageKey)
        defaults.set(true, forKey: Self.doneKey)
        let first = waiting
        waiting = false
        if first {
            Assistant.shared.startUp(asking: false, access: access)
        } else if !Assistant.shared.micReady && access.hearing() == .granted {
            Assistant.shared.hearingAnswered(true)
        }
    }

    // MARK: what the pages show

    /// Read again whenever a page appears and when the owner comes back from iOS Settings.
    func refresh(hasKey: (String) -> Bool = Keychain.has) async {
        hearing = access.hearing()
        keySaved = hasKey("key.gemini")
        notices = await access.notices()
    }
    func askHearing() {
        access.askHearing { [weak self] _ in Task { @MainActor in await self?.refresh() } }
    }
    func askNotices() async {
        await access.askNotices()
        await refresh()
    }
    /// Asked on first use too, for an owner who left the guide before its notifications page. False: nothing would ring.
    func canNotify() async -> Bool {
        if PhoneQuestion.canShow { await access.askNotices() }
        return await access.notices() == .granted
    }
    /// Why a timer or alarm (`what`) was not set.
    func cannotRing(_ what: String) async -> String {
        await access.notices() == .notAsked ? "I may not send notifications yet, so \(what) would not ring. " + PhoneQuestion.later
            : "Notifications are off, so \(what) would not ring, master. Allow them in iPhone Settings for Alfred, then ask me again."
    }

    // MARK: the key

    /// Only rules out what is clearly no Gemini key; whether it works, Google says at the first question.
    static func looksLikeKey(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (20...256).contains(t.count) && !t.hasPrefix("sk-")
            && !t.hasPrefix("gen-lang-client-")   // AI Studio shows this project ID beside the keys
            && t.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    /// True once saved. What doesn't look like a key leaves a saved one as it is.
    func saveKey(_ text: String, store: (String, String) -> Bool = { Keychain.set($0, $1) }) -> Bool {
        guard Self.looksLikeKey(text) else {
            keyNote = "That does not look like a Gemini key, master. I have changed nothing."
            return false
        }
        guard store("key.gemini", text) else {
            keyNote = "I couldn't save the key, master. Please try again."
            return false
        }
        keySaved = true
        keyNote = Settings.shared.provider == .gemini ? "Key saved, master."
            : "Key saved. To use it, choose Google Gemini in Settings."
        return true
    }

    /// "Next" and "Later". A pasted key is saved first and the page stays, so what became of it is read; the next
    /// tap goes on. True when a key was saved just now.
    func leave(later: Bool, pasted: String, store: (String, String) -> Bool = { Keychain.set($0, $1) }) -> Bool {
        if page == 1 && !pasted.isEmpty { return saveKey(pasted, store: store) }
        if later { close() } else { next() }
        return false
    }

    /// No model is called without a price and a limit. For a free key: 0 for each Gemini model, and one cent a day
    /// as the limit. Whatever the owner entered before stays.
    nonisolated static func markGeminiFree(_ now: SpendSnapshot, setPrice: (String, ModelPrice) throws -> Void,
                               setLimits: (MeterSettings) throws -> Void) -> Bool {
        guard now.problem == nil else { return false }
        do {
            for model in Provider.gemini.models {
                let key = Spending.modelKey(.gemini, model)
                if now.prices[key] == nil { try setPrice(key, ModelPrice(inputMicrosPerMillion: 0, outputMicrosPerMillion: 0)) }
            }
            if now.settings == nil {
                try setLimits(try MeterSettings(capMicros: 10_000, windowSecs: 86_400,
                                                maxConcurrentCalls: Spending.defaultMaxConcurrentCalls,
                                                maxInputTokens: Spending.defaultMaxInputTokens,
                                                maxOutputTokens: Spending.defaultMaxOutputTokens))
            }
            return true
        } catch {
            return false
        }
    }

    /// Only while "Only free services" is on: with it off, the owner may be paying for Gemini.
    func recordFreeKey() async {
        guard Settings.shared.freeOnly else { return }
        let done = await Task.detached {
            Self.markGeminiFree(Spending.shared.snapshot(), setPrice: { _ = try Spending.shared.setPrice($0, $1) },
                                setLimits: { _ = try Spending.shared.setLimits($0) })
        }.value
        if !done { keyNote = "Key saved, but please also fill in Settings, Spending, master." }
    }

    /// Only things he can do with what is allowed now.
    var examples: [String] {
        [notices == .granted ? "Set a timer for ten minutes." : "What is twelve percent of eighty?",
         "Remember that I take my tea without sugar.",
         "What's the weather in London?"]
    }
}

extension Assistant {
    /// What the start does once no guide stands in the way. `asking`: iOS may show its pop-ups.
    func startUp(asking: Bool, access: PermissionAccess) {
        Task { [weak self] in
            if asking { await access.askNotices() }
            await ButlerReminders.refreshSigningReminder()
            await self?.scheduleBriefing()
        }
        if asking {
            access.askHearing { [weak self] ok in self?.hearingAnswered(ok) }
        } else if access.hearing() == .granted {
            hearingAnswered(true)
        }
    }

    func hearingAnswered(_ ok: Bool) {
        micReady = ok
        if !ok {
            addLog("system", "Microphone or speech recognition is off. Turn them on in Settings › Apps › Alfred.")
        } else if settings.alwaysListen {
            voice.start()
            phase = .listening
        }
    }
}

// MARK: - the screens

/// Shows the guide in place of the tabs while it is open.
struct FirstStartGate<Content: View>: View {
    @ObservedObject private var first = FirstStart.shared
    @ViewBuilder var content: () -> Content
    var body: some View {
        if let page = first.page { FirstStartView(page: page) } else { content() }
    }
}

struct FirstStartRow: View {
    var body: some View {
        Button("Show the first-start guide again") { FirstStart.shared.showAgain() }
    }
}

struct FirstStartView: View {
    let page: Int
    @ObservedObject private var first = FirstStart.shared
    @ObservedObject private var s = Settings.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var keyDraft = ""

    static let titles = ["At your service, master", "My brain", "Hearing you", "Notifications", "Name and voice", "On your Lock Screen", "Try it"]
    private static let pictures = ["standby", "thinking", "listening", "tray", "yes", "yes", "yes"]

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ButlerArt.image(Self.pictures[page])
                            .resizable().scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 150)
                            .accessibilityHidden(true)
                        Text(Self.titles[page]).font(.title.bold()).foregroundStyle(Theme.accent)
                            .accessibilityAddTraits(.isHeader)
                        content
                    }
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                }
                .id(page)   // each page starts at its top
                bar
            }
        }
        .tint(Theme.accent)
        .task(id: page) { await first.refresh() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await first.refresh() } } }
        .onChange(of: page) { _, _ in
            keyDraft = ""
            UIAccessibility.post(notification: .screenChanged, argument: nil)   // VoiceOver starts at the new page
        }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case 0:
            line("I am Alfred, your butler on this iPhone. You talk or type, and I help.")
            line("What I remember, your notes and your keys are kept on this iPhone. What you ask goes to the AI service you choose, with any saved memories that help. You can stop sharing memories in Settings.")
            line("I ask for calendar, reminders, contacts, photos, camera and location only when you first need them.")
            line("On a locked iPhone I keep private things back. Lock Screen buttons wait until you unlock.")
        case 1:
            brain
        case 2:
            line("I need the microphone to hear you, and speech recognition to turn it into words. Where your iPhone cannot do that itself, Apple does it.")
            permission(first.hearing, ask: "Allow hearing", granted: "Both are allowed, master.",
                       refused: "Microphone or speech recognition is off. Open iPhone Settings for Alfred and switch both on, master.") { first.askHearing() }
            line("Without them you can still type to me.")
        case 3:
            line("With notifications I can tell you when a timer or an alarm of mine is done.")
            permission(first.notices, ask: "Allow notifications", granted: "Notifications are allowed, master.",
                       refused: "Notifications are off. Open iPhone Settings for Alfred and allow them, master.") { Task { await first.askNotices() } }
            line("Without them my timers stay silent.")
        case 4:
            line("What should I call you?")
            field(TextField("Your name, or sir", text: $s.callMe).accessibilityLabel("What I should call you"))
            line("And what is my name?")
            field(TextField("Alfred", text: $s.name).accessibilityLabel("My name"))
            line("How fast should I speak?")
            Slider(value: $s.speechRate, in: 0.35...0.65).frame(minHeight: 44).accessibilityLabel("Speaking speed")
            plain("Hear my voice") { Assistant.shared.previewVoice() }
            line("I wake to these words: \(s.wakeWords). Settings has more voices.")
        case 5:
            line("To add me to the Lock Screen, touch and hold the Lock Screen, tap Customize, then Lock Screen, then Add Widgets. Choose “Ask Alfred” or “Alfred Feature”.")
            line("For Control Center, open Control Center, tap +, then Add a Control and choose “Talk to Alfred”.")
            line("From the Lock Screen, iOS opens me only after Face ID or your passcode. Private things wait until you unlock.")
        default:
            line(first.hearing == .granted && s.alwaysListen ? "Say my name, then one of these. You can also type."
                 : "Type one of these on my screen.")
            ForEach(first.examples, id: \.self) { e in
                Text("“\(e)”").font(.body.italic()).fixedSize(horizontal: false, vertical: true)
            }
            if !first.keySaved && s.provider == .gemini {
                line("I have no key yet. Without one I can still do timers, reminders and sums, but not answer questions. Add one in Settings, under AI brain.").foregroundStyle(Theme.warning)
            }
            line("You can also say “\(Words.sayings[0])” or “\(Words.sayings[1])”.")
            line("Settings is the last tab at the bottom of the screen.")
        }
    }

    @ViewBuilder private var brain: some View {
        line("I think with Google Gemini, which has a free tier. To get a free key:")
        line("1. Tap the button and sign in to Google.\n2. Create an API key and copy it.\n3. Come back and paste it here.")
        plain("Get a free key") { openURL(FirstStart.keyPage) }
        field(SecureField(first.keySaved ? "Key saved. Paste to replace" : "Paste your key", text: $keyDraft)
            .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel("Gemini key"))
        plain("Save key") { if first.saveKey(keyDraft) { keySaved() } }
        if !first.keyNote.isEmpty { line(first.keyNote).foregroundStyle(Theme.highlight) }
        if s.freeOnly {
            line("Saving also notes in Settings, under Spending, that Gemini is free for you, with a limit of one cent a day if you have set none. It stays free only while its Google project has no billing, which I cannot see.")
        }
        line("On the free tier Google may use what you send to improve its products, and people there may read it.")
        line("If you tap Later: without a key I can still do timers, reminders and sums, but not answer questions. You can add one in Settings, under AI brain.")
    }

    private func keySaved() {
        keyDraft = ""
        Task { await first.recordFreeKey() }
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.body).fixedSize(horizontal: false, vertical: true)
    }

    private func field<V: View>(_ view: V) -> some View {
        view.padding(.horizontal, 12).frame(minHeight: 44)
            .background(Theme.backgroundTop, in: RoundedRectangle(cornerRadius: 10))
    }

    private func plain(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity, minHeight: 32) }
            .buttonStyle(.bordered).controlSize(.large)
    }

    @ViewBuilder private func permission(_ state: PermissionAccess.State, ask: String, granted: String, refused: String,
                                         request: @escaping () -> Void) -> some View {
        switch state {
        case .notAsked:
            plain(ask, action: request)
        case .granted:
            line(granted).foregroundStyle(Theme.mint)
        case .refused:
            line(refused).foregroundStyle(Theme.warning)
            plain("Open iPhone Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        }
    }

    private var bar: some View {
        VStack(spacing: 8) {
            Text("Page \(page + 1) of \(FirstStart.pages)").font(.footnote).foregroundStyle(Theme.mutedText)
            // Three in a row where they fit, otherwise one above the other.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { backButton; laterButton; nextButton }
                VStack(spacing: 8) { nextButton; backButton; laterButton }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)   // leaves room for the page above
        .padding(.horizontal, 20).padding(.vertical, 10)
    }

    private var backButton: some View {
        plain("Back") { first.back() }.disabled(page == 0)
    }
    private var laterButton: some View {
        plain("Later") {
            if first.leave(later: true, pasted: keyDraft) { keySaved() }
            else { keyDraft = "" }   // what was no key must not hold the guide open
        }
        .accessibilityHint("Closes the guide. Settings can show it again.")
    }
    private var nextButton: some View {
        Button {
            if first.leave(later: false, pasted: keyDraft) { keySaved() }
        } label: {
            Text(page + 1 == FirstStart.pages ? "Finish" : "Next").foregroundStyle(Theme.backgroundTop)
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
    }
}
