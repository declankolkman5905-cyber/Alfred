import SwiftUI
import AVFoundation
import Speech
import Contacts
import EventKit
import Photos
import CoreLocation
import LocalAuthentication
import UserNotifications

/// Declared worst first: the screen and the spoken line go by this order.
enum CheckState: Int, CaseIterable {
    case broken, needsYou, cantTell, offByChoice, good
    var word: String {
        switch self {
        case .broken: return "Broken"
        case .needsYou: return "Needs you"
        case .cantTell: return "Can't tell"
        case .offByChoice: return "Off by choice"
        case .good: return "Good"
        }
    }
}

enum CheckFix: Equatable { case ask, settings }

/// One line of the self-check. It never holds a key, a name of the owner's, a place or anything he said.
struct CheckResult: Identifiable, Equatable {
    let id: String
    let name: String
    let icon: String
    let state: CheckState
    let sentence: String
    var fix: CheckFix? = nil
}

enum SelfCheck {
    enum Access: CaseIterable { case granted, partly, never, refused, restricted, unknown }

    enum Permission: String, CaseIterable {
        case microphone, speech, notifications, calendar, reminders, contacts, location, photos, camera
        var name: String { self == .speech ? "Speech recognition" : rawValue.capitalized }
        var icon: String {
            switch self {
            case .microphone: return "mic"
            case .speech: return "waveform"
            case .notifications: return "bell"
            case .calendar: return "calendar"
            case .reminders: return "checklist"
            case .contacts: return "person.crop.circle"
            case .location: return "location"
            case .photos: return "photo"
            case .camera: return "camera"
            }
        }
        /// Without these he can't hear the owner or tell him the time is up.
        var essential: Bool { [.microphone, .speech, .notifications].contains(self) }
        fileprivate var use: String {
            switch self {
            case .microphone: return "hear you"
            case .speech: return "turn your voice into words"
            case .notifications: return "alert you when a timer or reminder is due"
            case .calendar: return "read and add events"
            case .reminders: return "read and add reminders"
            case .contacts: return "find the people you name"
            case .location: return "give local weather and directions"
            case .photos: return "look at your screenshots"
            case .camera: return "look through the camera"
            }
        }
    }

    struct Service: Equatable {
        var provider: Provider
        /// A key is saved; for the owner's own server, its address is filled in.
        var ready: Bool
        var chosen: Bool
        /// "Only free services" keeps it from being called.
        var mayCharge: Bool
        var meter = Meter.open
    }

    /// Whether the spend meter would let a call through; every AI call and online voice passes it.
    enum Meter: CaseIterable { case open, noLimits, noPrice, notFree, stopped }

    enum VoiceState: CaseIterable { case automatic, chosen, missing, cloud, noKey, mayCharge, unknown }

    /// What was read from the iPhone. nil: it couldn't be told.
    struct Facts {
        var access: [Permission: Access] = [:]
        var offlineSpeech: Bool?
        var passcode: Bool?
        var online: Bool?
        var services: [Service] = []
        var othersMayStepIn = true
        var voice = VoiceState.unknown
        /// Counts only for an online voice.
        var voiceMeter = Meter.open
        var screen: ShareState?
        var ultron: OwnerKeyStatus?
        var freeGB: Double?
        var signingLeft: TimeInterval?
    }

    // MARK: the decision

    static func results(_ f: Facts) -> [CheckResult] {
        var out = Permission.allCases.map { permission($0, f.access[$0] ?? .unknown) }
        func add(_ id: String, _ name: String, _ icon: String, _ state: CheckState, _ sentence: String) {
            out.append(CheckResult(id: id, name: name, icon: icon, state: state, sentence: sentence))
        }

        let offline = ("offlineSpeech", "Offline speech", "wifi.slash")
        switch f.offlineSpeech {
        case true?: add(offline.0, offline.1, offline.2, .good, "I can understand your language without the internet.")
        case false?: add(offline.0, offline.1, offline.2, .needsYou, "No offline speech for your language, so I can't wait for my name. Use the Talk button.")
        case nil: add(offline.0, offline.1, offline.2, .cantTell, "I can't tell whether your language works offline.")
        }
        switch f.passcode {
        case true?: add("passcode", "Face ID or passcode", "lock.shield", .good, "Your iPhone is locked with Face ID or a passcode.")
        case false?: add("passcode", "Face ID or passcode", "lock.shield", .needsYou, "Set a passcode in the Settings app, so only you can approve actions.")
        case nil: add("passcode", "Face ID or passcode", "lock.shield", .cantTell, "I can't tell whether a passcode is set.")
        }
        switch f.online {
        case true?: add("internet", "Internet", "wifi", .good, "You're online.")
        case false?: add("internet", "Internet", "wifi", .needsYou, "No internet. Turn on Wi-Fi or mobile data.")
        case nil: add("internet", "Internet", "wifi", .cantTell, "I can't tell yet. Tap Check again.")
        }

        for s in f.services {
            let (state, sentence) = service(s, othersMayStepIn: f.othersMayStepIn)
            add("ai." + s.provider.rawValue, s.provider == .custom ? "Your own AI server" : s.provider.label, "sparkles", state, sentence)
        }

        let (voiceState, voiceLine) = voice(f.voice, f.voiceMeter)
        add("voice", "Voice", "person.wave.2", voiceState, voiceLine)

        let (screenState, screenLine) = screen(f.screen)
        add("screen", "Screen sharing", "rectangle.on.rectangle", screenState, screenLine)

        switch f.ultron {
        case .ready?: add("ultron", "ULTRON", "key", .good, "The owner key is in place.")
        case .needsReset?: add("ultron", "ULTRON", "key", .needsYou, "Reset the owner key in Settings, under Owner key.")
        case .notSetUp?: add("ultron", "ULTRON", "key", .needsYou, "There is no owner key yet. Close Alfred, open him again, then check again.")
        case .unavailable?: add("ultron", "ULTRON", "key", .broken, "The owner key can't be reached. Install me again from your Mac, the same way as last time.")
        case nil: add("ultron", "ULTRON", "key", .cantTell, "I can't tell how ULTRON is doing.")
        }

        if let gb = f.freeGB {
            if gb < 0.2 { add("storage", "Free storage", "internaldrive", .broken, "The iPhone is almost full. Delete something you don't need.") }
            else if gb < 1 { add("storage", "Free storage", "internaldrive", .needsYou, "Less than a gigabyte is free. Make some room soon.") }
            else { add("storage", "Free storage", "internaldrive", .good, "There is enough room.") }
        } else {
            add("storage", "Free storage", "internaldrive", .cantTell, "I can't tell how much room is free.")
        }

        let (signState, signLine) = signing(f.signingLeft)
        add("signing", "Apple signature", "signature", signState, signLine)

        // Problems first; within a state the order above stays.
        return out.enumerated().sorted { ($0.element.state.rawValue, $0.offset) < ($1.element.state.rawValue, $1.offset) }.map(\.element)
    }

    private static func permission(_ p: Permission, _ a: Access) -> CheckResult {
        let state: CheckState, sentence: String
        var fix: CheckFix? = .settings
        switch a {
        case .granted:
            state = .good; fix = nil
            sentence = "Allowed, so I can \(p.use)."
        case .partly:
            state = p == .photos || p == .contacts ? .offByChoice : .needsYou
            switch p {
            case .photos: sentence = "You let me see only chosen photos, so I may miss a new screenshot."
            case .contacts: sentence = "You let me see only chosen contacts."
            case .calendar: sentence = "I may add events but not read them. Allow full access in Settings."
            case .location: sentence = "The arrival brief needs location set to Always."
            default: sentence = "Only partly allowed. Allow it fully in Settings."
            }
        case .never:
            state = .needsYou; fix = .ask
            sentence = "Not asked yet. Tap Fix and allow it, so I can \(p.use)."
        case .refused:
            state = p.essential ? .needsYou : .offByChoice
            sentence = "You said no, so I can't \(p.use). Tap Fix to change that."
        case .restricted:
            state = .needsYou
            sentence = "This iPhone's restrictions block it. Check Screen Time in Settings."
        case .unknown:
            state = .cantTell; fix = nil
            sentence = "I can't tell whether this is allowed."
        }
        return CheckResult(id: p.rawValue, name: p.name, icon: p.icon, state: state, sentence: sentence, fix: fix)
    }

    private static func service(_ s: Service, othersMayStepIn: Bool) -> (CheckState, String) {
        if !s.ready {
            if !s.chosen { return (.offByChoice, "Not set up. You don't need it.") }
            return (.needsYou, s.provider == .custom ? "Enter your server's address in Settings, under AI brain."
                                                    : "Paste its key in Settings, under AI brain.")
        }
        if s.mayCharge {
            return s.chosen ? (.needsYou, "It may charge, and Only free services is on. Choose Gemini in Settings.")
                            : (.offByChoice, "It may charge, so Only free services keeps it off.")
        }
        if !s.chosen && !othersMayStepIn { return (.offByChoice, "Set up, but you told me to use only your chosen service.") }
        // One that isn't chosen only can't step in: no reason to nag.
        if let why = refusal(s.meter) { return (s.chosen ? .needsYou : .offByChoice, why) }
        return (.good, "Set up. I haven't asked it anything, so I can't promise it answers.")
    }

    private static func refusal(_ m: Meter) -> String? {
        switch m {
        case .open: return nil
        case .noLimits: return "Enter a spending cap, a window and its price in Settings, under Spending."
        case .noPrice: return "Enter its price in Settings, under Spending. If it's free for you, enter 0."
        case .notFree: return "Only free services is on, but its price isn't 0. Check Settings, under Spending."
        case .stopped: return "My spend meter has stopped paid and free calls. See Settings, under Spending."
        }
    }

    /// `keys`: the price keys a call may use. Any one the meter accepts is enough.
    static func meter(_ keys: [String], _ snap: SpendSnapshot, freeOnly: Bool) -> Meter {
        if snap.problem != nil || snap.status?.circuitOpen == true { return .stopped }
        if snap.settings == nil { return .noLimits }
        let priced = keys.filter { snap.prices[$0] != nil }
        if priced.isEmpty { return .noPrice }
        if freeOnly && !priced.contains(where: { SpendRules.paidRefusal($0, snap.prices[$0]) == nil }) { return .notFree }
        return .open
    }

    private static func voice(_ v: VoiceState, _ m: Meter) -> (CheckState, String) {
        if v == .cloud, let why = refusal(m) { return (.needsYou, why) }
        switch v {
        case .automatic: return (.good, "I'm using the iPhone's voice.")
        case .chosen: return (.good, "Your chosen voice is on this iPhone.")
        case .cloud: return (.good, "Your online voice has a key. I haven't tried it.")
        case .missing: return (.needsYou, "Your chosen voice is gone. Pick one in Settings, under Voice.")
        case .noKey: return (.needsYou, "Your online voice has no key. Add it in Settings, under Voice.")
        case .mayCharge: return (.offByChoice, "Your online voice may charge, so I use the iPhone's voice.")
        case .unknown: return (.cantTell, "I can't tell whether your voice is there.")
        }
    }

    private static func screen(_ s: ShareState?) -> (CheckState, String) {
        switch s {
        case .noExtension?: return (.broken, "Alfred Screen was left out. Install me from your Mac again, as last time, with app extensions.")
        case .noFolder?: return (.broken, "No shared folder for screen pictures. Install me again from your Mac, as last time.")
        case .never?, .ended?: return (.offByChoice, "Installed, but not sharing. Tap Screen when you want me to look.")
        case .starting?: return (.cantTell, "Sharing is just starting. Check again in a moment.")
        case .noPicture?: return (.needsYou, "No picture reaches me. Stop sharing, then start it again.")
        case .lost?: return (.offByChoice, "Screen sharing stopped by itself. Tap Screen to start it again.")
        case .unseen?: return (.offByChoice, "Your screen is recorded or mirrored, but not to me. Tap Screen to share it.")
        case .live?: return (.good, "I can see your screen.")
        case nil: return (.cantTell, "I can't tell whether screen sharing works.")
        }
    }

    private static func signing(_ left: TimeInterval?) -> (CheckState, String) {
        guard let left else { return (.cantTell, "I can't read when my signature ends.") }
        if left <= 0 { return (.broken, "My signature has ended. Install me again from your Mac, the same way as last time.") }
        let days = Int(left / 86_400)
        if days == 0 { return (.needsYou, "My signature ends within a day. Install me again from your Mac, the same way as last time.") }
        let count = "\(days) more day\(days == 1 ? "" : "s")"
        if days == 1 { return (.needsYou, "Only \(count). Install me again from your Mac soon, the same way as last time.") }
        return (.good, "Signed for \(count).")
    }

    // MARK: by voice

    /// `words`: a whole sentence as Assistant.nameless leaves it. Part of a longer one never counts.
    static func isRequest(_ words: String) -> Bool {
        let ask = "check yourself( over)?|check your ?self|check your systems?|diagnose yourself|are you working( properly| correctly)?|is everything working( properly| correctly)?|((run|do|perform) (a |the |your )?)?(self ?check|self ?test)|(run|do|perform) (a |the |your )?(system check|diagnostics?)"
        return words.range(of: "^((hey|ok|okay) )?((can|could|will|would) you )?(\(ask))( now| for me)?$", options: .regularExpression) != nil
    }

    /// At most three short sentences, however much is wrong.
    static func summary(_ results: [CheckResult]) -> String {
        let bad = results.filter { $0.state == .broken || $0.state == .needsYou }.sorted { $0.state.rawValue < $1.state.rawValue }
        let unsure = results.filter { $0.state == .cantTell }
        let words = ["No", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten"]
        func count(_ n: Int) -> String { n < words.count ? words[n] : "\(n)" }
        func list(_ r: [CheckResult]) -> String {
            let n = r.map(\.name)
            if n.count > 3 { return "\(n[0]), \(n[1]) and \(n.count - 2) more" }
            return n.count < 2 ? n.joined() : n.dropLast().joined(separator: ", ") + " and " + n[n.count - 1]
        }
        if bad.isEmpty {
            return unsure.isEmpty ? "All is well, master." : "Nothing needs you, master. I couldn't check \(list(unsure))."
        }
        let head = bad.count == 1 ? "One thing needs you" : "\(count(bad.count)) things need you"
        return "\(head), master: \(list(bad)). See Self-check in Settings, under Diagnostics."
    }

    // MARK: reading the iPhone (status calls only: none of these may show a permission prompt)

    /// The list as it stands now, problems first.
    static func current() async -> [CheckResult] { results(await read()) }

    @MainActor static func read() async -> Facts {
        let s = Settings.shared
        var f = Facts()

        switch AVAudioApplication.shared.recordPermission {
        case .granted: f.access[.microphone] = .granted
        case .denied: f.access[.microphone] = .refused
        case .undetermined: f.access[.microphone] = .never
        @unknown default: break
        }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: f.access[.speech] = .granted
        case .denied: f.access[.speech] = .refused
        case .restricted: f.access[.speech] = .restricted
        case .notDetermined: f.access[.speech] = .never
        @unknown default: break
        }
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: f.access[.notifications] = .granted
        case .denied: f.access[.notifications] = .refused
        case .notDetermined: f.access[.notifications] = .never
        @unknown default: break
        }
        f.access[.calendar] = access(EKEventStore.authorizationStatus(for: .event))
        f.access[.reminders] = access(EKEventStore.authorizationStatus(for: .reminder))
        let contacts = CNContactStore.authorizationStatus(for: .contacts)
        switch contacts {
        case .authorized: f.access[.contacts] = .granted
        case .denied: f.access[.contacts] = .refused
        case .restricted: f.access[.contacts] = .restricted
        case .notDetermined: f.access[.contacts] = .never
        default: if #available(iOS 18.0, *), contacts == .limited { f.access[.contacts] = .partly }
        }
        switch LocationService.shared.authorization {
        case .authorizedAlways: f.access[.location] = .granted
        case .authorizedWhenInUse: f.access[.location] = s.arrivalBriefOn ? .partly : .granted
        case .denied: f.access[.location] = .refused
        case .restricted: f.access[.location] = .restricted
        case .notDetermined: f.access[.location] = .never
        @unknown default: break
        }
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: f.access[.photos] = .granted
        case .limited: f.access[.photos] = .partly
        case .denied: f.access[.photos] = .refused
        case .restricted: f.access[.photos] = .restricted
        case .notDetermined: f.access[.photos] = .never
        @unknown default: break
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: f.access[.camera] = .granted
        case .denied: f.access[.camera] = .refused
        case .restricted: f.access[.camera] = .restricted
        case .notDetermined: f.access[.camera] = .never
        @unknown default: break
        }

        f.offlineSpeech = SFSpeechRecognizer(locale: Locale(identifier: s.language))?.supportsOnDeviceRecognition
        var error: NSError?
        if LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) { f.passcode = true }
        else if error?.code == LAError.passcodeNotSet.rawValue { f.passcode = false }

        // The monitor needs a moment the first time it is asked.
        for _ in 0..<10 where NetMonitor.shared.status == "checking" { try? await Task.sleep(nanoseconds: 100_000_000) }
        let net = NetMonitor.shared.status
        f.online = net == "checking" ? nil : net != "offline"

        f.othersMayStepIn = s.useOtherServices
        // Reads the meter's files, so off the main thread.
        let spend = await Task.detached { Spending.shared.snapshot() }.value
        f.services = Provider.allCases.map { p in
            let chosen = p == s.provider
            let model = (chosen ? s.modelList.first : p.models.first) ?? ""
            let ready = p == .custom ? !s.baseURL.isEmpty : Keychain.has("key." + p.rawValue)
            return Service(provider: p, ready: ready, chosen: chosen,
                           mayCharge: s.freeOnly && !SpendRules.canBeFree(Spending.modelKey(p, model)),
                           // As ModelChoice does: a service stepping in is asked with its first model only.
                           meter: meter((chosen ? s.modelList : [model]).map { Spending.modelKey(p, $0) }, spend, freeOnly: s.freeOnly))
        }

        if let p = CloudProvider(rawValue: s.voiceEngine) {
            f.voiceMeter = meter([Spending.voiceKey(p, CloudVoice.model(p))], spend, freeOnly: s.freeOnly)
            if s.freeOnly && !SpendRules.canBeFree(Spending.voiceKey(p, "")) { f.voice = .mayCharge }
            else { f.voice = Keychain.has(p.keyAccount) ? .cloud : .noKey }
        } else {
            let id = s.voiceEngine == "personal" ? s.personalVoiceID : s.voiceID
            if id.isEmpty { f.voice = .automatic }
            else { f.voice = AVSpeechSynthesisVoice(identifier: id) == nil ? .missing : .chosen }
        }

        f.screen = SharedScreen.state
        f.ultron = await UltronHost.shared.ownerKeyStatus
        let free = Telemetry.freeStorageGB()
        f.freeGB = free > 0 ? free : nil
        f.signingLeft = ButlerReminders.signingExpirationDate()?.timeIntervalSinceNow
        return f
    }

    private static func access(_ s: EKAuthorizationStatus) -> Access {
        switch s {
        case .notDetermined: return .never
        case .denied: return .refused
        case .restricted: return .restricted
        default:
            if s == .fullAccess { return .granted }
            return s == .writeOnly ? .partly : .unknown
        }
    }

    /// The owner tapped Fix on a permission that was never asked.
    @MainActor static func ask(_ p: Permission) async {
        switch p {
        case .microphone: _ = await AVAudioApplication.requestRecordPermission()
        case .speech: await withCheckedContinuation { done in SFSpeechRecognizer.requestAuthorization { _ in done.resume() } }
        case .notifications: await Notify.requestPermission()
        case .calendar: _ = await CalendarService.eventsOK()
        case .reminders: _ = await CalendarService.remindersOK()
        case .contacts: _ = try? await CNContactStore().requestAccess(for: .contacts)
        case .location: LocationService.shared.requestPermission()   // answered later; the screen reads again when it is back
        case .photos: _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        case .camera: _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        // As "Grant all permissions" does.
        if (p == .microphone || p == .speech), AVAudioApplication.shared.recordPermission == .granted,
           SFSpeechRecognizer.authorizationStatus() == .authorized {
            Assistant.shared.micReady = true
            if Settings.shared.alwaysListen { Assistant.shared.voice.start() }
        }
    }
}

/// Settings, Diagnostics, Self-check.
struct SelfCheckView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var results: [CheckResult] = []
    @State private var checking = false

    var body: some View {
        List {
            Section {
                ForEach(results) { row($0) }
            } footer: {
                Text("Checking asks no AI service and no permission.")
            }
            Section {
                Button(checking ? "Checking…" : "Check again") { Task { await check() } }
                    .frame(minHeight: 44)
                    .disabled(checking)
            }
        }
        .eveningPage()
        .navigationTitle("Self-check")
        .task { await check() }
        // Back from the Settings app or a permission question.
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await check() } } }
    }

    private func row(_ r: CheckResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: r.icon).frame(minWidth: 28).foregroundStyle(colour(r.state)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.name).bold()
                    Text(r.state.word).font(.caption).foregroundStyle(colour(r.state))
                    Text(r.sentence).font(.footnote).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if let fix = r.fix {
                Button { Task { await apply(fix, to: r) } } label: {
                    Text("Fix").frame(minWidth: 44, minHeight: 30)
                }
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
                .accessibilityLabel("Fix \(r.name)")
            }
        }
    }

    private func colour(_ s: CheckState) -> Color {
        switch s {
        case .broken: return .red
        case .needsYou: return .orange
        case .good: return .green
        case .cantTell, .offByChoice: return .secondary
        }
    }

    private func check() async {
        checking = true
        results = await SelfCheck.current()
        checking = false
    }

    private func apply(_ fix: CheckFix, to r: CheckResult) async {
        if fix == .ask, let p = SelfCheck.Permission(rawValue: r.id) {
            await SelfCheck.ask(p)
            await check()
        } else if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }
}
