import AVFoundation
import Contacts
import CoreLocation
import EventKit
import MachO
import MetricKit
import Photos
import Speech
import SwiftUI
import UIKit
import UserNotifications

/// What the note may say, and nothing else: an allow-list, so a new store can't leak into it.
/// Every text field is checked again by `ProblemNote.text` before it is written out.
struct ProblemFacts {
    var made = Date()
    var appVersion = "", build = "", system = "", device = "", language = ""
    var width = 0, height = 0
    var textSize = ""
    var freeGB: Int?
    var provider = Provider.gemini
    var model = ""
    var brainKeys: [Provider: Bool] = [:]
    var voiceKeys: [CloudProvider: Bool] = [:]
    var freeOnly = true, shareMemories = true
    var screenMode = "", approvalMode = ""
    var permissions: [(name: String, state: String)] = []
    var ultron = OwnerKeyStatus.unavailable
    var sharing = ShareState.never
    /// Newest first.
    var log: [ActionLogEntry] = []
    var crash: CrashReport?
    /// The self-check's list goes here. Names and states must be fixed words from the code.
    var checks: [(name: String, state: String)] = []
}

/// A text the owner can send for a repair. Nothing here sends it.
enum ProblemNote {
    static let maxLength = 6_000
    static let maxWords = 1_500

    static func text(_ f: ProblemFacts, words: String = "") -> String {
        let said = String(words.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxWords))
        var l = ["Alfred problem note, \(stamp(f.made))", "",
                 "What went wrong:", said.isEmpty ? "(nothing added)" : said, "",
                 "App \(version(f.appVersion)) (\(version(f.build)))",
                 "iOS \(version(f.system))",
                 "iPhone \(shaped(f.device, "[A-Za-z]{2,12}[0-9]{1,2},[0-9]{1,2}"))",
                 "Language \(shaped(f.language, "[a-z]{2,3}([-_][A-Z]{2})?"))",
                 "Screen \(f.width) x \(f.height) points, text size \(shaped(f.textSize, "(Accessibility)?X{0,3}[SML]"))",
                 "Free storage \(f.freeGB.map { $0 < 1 ? "under 1 GB" : "about \($0) GB" } ?? "unknown")",
                 "AI service \(f.provider.label), model \(model(f.model, f.provider))",
                 "Keys saved: " + (Provider.allCases.map { "\($0.label) \(yes(f.brainKeys[$0] == true))" }
                    + CloudProvider.allCases.filter(\.hasOwnKey).map { "\($0.label) \(yes(f.voiceKeys[$0] == true))" }).joined(separator: ", "),
                 "Only free services: \(yes(f.freeOnly))",
                 "Share memories: \(yes(f.shareMemories))",
                 "Screen mode: \(oneOf(f.screenMode, ["auto", "always", "never"]))",
                 "Approval mode: \(oneOf(f.approvalMode, ["smart", "always"]))",
                 "Permissions: " + f.permissions.map { "\($0.name) \($0.state)" }.joined(separator: ", "),
                 "ULTRON: \(line(f.ultron))",
                 "Screen sharing: \(line(f.sharing))"]
        if !f.checks.isEmpty {
            l += ["", "Self-check:"] + f.checks.prefix(15).map { String("\($0.name): \($0.state)".prefix(80)) }
        }
        let errors = f.log.filter { $0.outcome == .failed || $0.outcome == .blockedByUltron }.prefix(5).map { code($0.code) }
        l += ["", "Last errors: " + (errors.isEmpty ? "none" : errors.joined(separator: ", ")), "", "Recent actions:"]
        l += f.log.isEmpty ? ["none"] : f.log.prefix(20).map { "\(stamp($0.time)) \(code($0.code))" }
        l += ["", "Last crash:"] + (f.crash.map(crashLines) ?? ["none reported"])
        return String(l.joined(separator: "\n").prefix(maxLength))
    }

    private static func crashLines(_ c: CrashReport) -> [String] {
        func number(_ n: Int?) -> String { n.flatMap { (0..<100).contains($0) ? "\($0)" : nil } ?? "unknown" }
        // Only the names of code that is part of Alfred's own process can be written.
        let images = CrashReport.loadedBinaries
        return ["\(c.kind.rawValue), \(stamp(c.date)), version \(version(c.version)), signal \(number(c.signal)), exception \(number(c.exception))"]
            + c.frames.prefix(CrashReport.maxFrames).map { "\(images.contains($0.binary) ? $0.binary : "other") +\($0.offset)" }
    }

    private static func shaped(_ s: String, _ pattern: String) -> String {
        s.range(of: "\\A(?:\(pattern))\\z", options: .regularExpression) != nil ? s : "unknown"
    }
    private static func version(_ s: String) -> String { shaped(s, "[0-9]{1,8}(\\.[0-9]{1,8}){0,3}") }
    private static func oneOf(_ s: String, _ known: [String]) -> String { known.contains(s) ? s : "unknown" }
    private static func yes(_ b: Bool) -> String { b ? "yes" : "no" }
    /// A model name typed by hand could be anything, a pasted key included.
    private static func model(_ s: String, _ p: Provider) -> String {
        s.isEmpty ? "automatic" : p.choices.contains(s) ? s : "typed by hand (not shown)"
    }
    private static func code(_ s: String) -> String { ActionLog.reasons[s] == nil ? ActionLog.unknown : s }

    private static func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    private static func line(_ s: OwnerKeyStatus) -> String {
        switch s {
        case .ready: return "owner key ready"
        case .needsReset: return "owner key needs a reset"
        case .notSetUp: return "owner key not set up"
        case .unavailable: return "owner key unavailable"
        }
    }

    private static func line(_ s: ShareState) -> String {
        switch s {
        case .noExtension: return "extension missing"
        case .noFolder: return "shared folder missing"
        case .never: return "never started"
        case .starting: return "starting"
        case .noPicture: return "on, no picture"
        case .ended: return "off"
        case .lost: return "stopped by itself"
        case .unseen: return "screen captured, no picture"
        case .live: return "on"
        }
    }

    // MARK: gathering

    /// Reads without ever asking for a permission or unlocking anything.
    @MainActor static func gather(checks: [(name: String, state: String)] = [], log: ActionLogStore = .shared) async -> ProblemFacts {
        let s = Settings.shared
        var f = ProblemFacts()
        let info = Bundle.main.infoDictionary
        f.appVersion = info?["CFBundleShortVersionString"] as? String ?? ""
        f.build = info?["CFBundleVersion"] as? String ?? ""
        let os = ProcessInfo.processInfo.operatingSystemVersion
        f.system = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        var u = utsname()
        uname(&u)
        f.device = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        f.language = s.language
        f.width = Int(UIScreen.main.bounds.width)
        f.height = Int(UIScreen.main.bounds.height)
        f.textSize = UIScreen.main.traitCollection.preferredContentSizeCategory.rawValue
            .replacingOccurrences(of: "UICTContentSizeCategory", with: "")
        let space = try? Files.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        f.freeGB = space?.volumeAvailableCapacityForImportantUsage.map { Int((Double($0) / 1e9).rounded()) }
        f.provider = s.provider
        f.model = s.model
        for p in Provider.allCases { f.brainKeys[p] = Keychain.has("key." + p.rawValue) }
        for p in CloudProvider.allCases where p.hasOwnKey { f.voiceKeys[p] = Keychain.has(p.keyAccount) }
        f.freeOnly = s.freeOnly
        f.shareMemories = s.shareContextWithAI
        f.screenMode = s.screenMode
        f.approvalMode = s.approvalMode
        f.permissions = await permissions()
        f.ultron = await UltronHost.shared.ownerKeyStatus
        f.sharing = SharedScreen.state
        f.log = await log.snapshot()
        f.crash = CrashReports.shared.last()
        f.checks = checks
        return f
    }

    /// With the self-check: its names and states are fixed words, nothing the owner typed.
    @MainActor static func full(log: ActionLogStore = .shared) async -> ProblemFacts {
        await gather(checks: await SelfCheck.current().map { (name: $0.name, state: $0.state.word) }, log: log)
    }

    @MainActor private static func permissions() async -> [(name: String, state: String)] {
        let microphone: String
        switch AVAudioApplication.shared.recordPermission {
        case .granted: microphone = "yes"
        case .denied: microphone = "no"
        default: microphone = "not asked"
        }
        let speech: String
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: speech = "yes"
        case .notDetermined: speech = "not asked"
        default: speech = "no"
        }
        func calendar(_ type: EKEntityType) -> String {
            switch EKEventStore.authorizationStatus(for: type) {
            case .fullAccess: return "yes"
            case .writeOnly: return "add only"
            case .notDetermined: return "not asked"
            default: return "no"
            }
        }
        let contacts: String
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: contacts = "yes"
        case .notDetermined: contacts = "not asked"
        case .denied, .restricted: contacts = "no"
        default: contacts = "limited"
        }
        let photos: String
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: photos = "yes"
        case .limited: photos = "limited"
        case .notDetermined: photos = "not asked"
        default: photos = "no"
        }
        let location: String
        switch LocationService.shared.authorization {
        case .authorizedAlways: location = "always"
        case .authorizedWhenInUse: location = "while in use"
        case .notDetermined: location = "not asked"
        default: location = "no"
        }
        let notifications: String
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: notifications = "yes"
        case .notDetermined: notifications = "not asked"
        default: notifications = "no"
        }
        return [("microphone", microphone), ("speech", speech), ("calendar", calendar(.event)),
                ("reminders", calendar(.reminder)), ("contacts", contacts), ("photos", photos),
                ("location", location), ("notifications", notifications)]
    }
}

// MARK: - Crashes

/// The last crash iOS reported, as numbers and code names only.
struct CrashReport: Codable, Equatable {
    enum Kind: String, Codable { case crash, hang }
    struct Frame: Codable, Equatable { var binary: String; var offset: Int }
    static let maxFrames = 25

    var kind: Kind
    var signal: Int?
    var exception: Int?
    var version: String
    var date: Date
    var frames: [Frame]

    static var loadedBinaries: Set<String> {
        Set((0..<_dyld_image_count()).compactMap { i in
            _dyld_get_image_name(i).map { (String(cString: $0) as NSString).lastPathComponent }
        })
    }

    /// The stack that crashed, innermost first, from MetricKit's call stack tree.
    static func frames(fromCallStackJSON data: Data) -> [Frame] {
        guard let tree = (try? JSONSerialization.jsonObject(with: trimmed(data))) as? [String: Any],
              let stacks = tree["callStacks"] as? [[String: Any]],
              let stack = stacks.first(where: { $0["threadAttributed"] as? Bool == true }) ?? stacks.first else { return [] }
        var out: [Frame] = []
        var next = (stack["callStackRootFrames"] as? [[String: Any]])?.first
        while let frame = next, out.count < maxFrames {
            if let name = frame["binaryName"] as? String, let offset = frame["offsetIntoBinaryTextSegment"] as? Int {
                out.append(Frame(binary: String(name.prefix(64)), offset: offset))
            }
            next = (frame["subFrames"] as? [[String: Any]])?.first
        }
        return out
    }

    /// Every caller nests two levels deeper and JSONSerialization refuses about 512, so a runaway recursion
    /// would leave no frames. Whatever lies deeper than the frames we keep is emptied first.
    private static func trimmed(_ data: Data) -> Data {
        let deepest = 2 * maxFrames + 10
        var out = Data(), depth = 0, inString = false, escaped = false
        for byte in data {
            var keep = depth <= deepest
            if inString {
                if escaped { escaped = false }
                else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { inString = false }
            } else if byte == UInt8(ascii: "\"") {
                inString = true
            } else if byte == UInt8(ascii: "{") || byte == UInt8(ascii: "[") {
                depth += 1
            } else if byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") {
                depth -= 1
                keep = depth <= deepest
            }
            if keep { out.append(byte) }
        }
        return out
    }
}

/// Keeps one small file with the newest report. It never leaves the iPhone by itself.
final class CrashReports: NSObject, MXMetricManagerSubscriber {
    static let shared = CrashReports()
    private static let maxFileBytes = 20_000

    let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ultron/last-crash.json")

    func start() {
        MXMetricManager.shared.add(self)
        take(MXMetricManager.shared.pastDiagnosticPayloads)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) { take(payloads) }

    private func take(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads {
            for d in p.crashDiagnostics ?? [] {
                keep(CrashReport(kind: .crash, signal: d.signal?.intValue, exception: d.exceptionType?.intValue,
                                 version: d.applicationVersion, date: p.timeStampEnd,
                                 frames: CrashReport.frames(fromCallStackJSON: d.callStackTree.jsonRepresentation())))
            }
            for d in p.hangDiagnostics ?? [] {
                keep(CrashReport(kind: .hang, version: d.applicationVersion, date: p.timeStampEnd,
                                 frames: CrashReport.frames(fromCallStackJSON: d.callStackTree.jsonRepresentation())))
            }
        }
    }

    /// A newer report replaces an older one; a hang never replaces a crash.
    func keep(_ new: CrashReport) {
        if let old = last() {
            if old.kind == .crash && new.kind == .hang { return }
            if old.kind == new.kind && old.date > new.date { return }
        }
        guard let data = try? JSONEncoder().encode(new) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// Nil when there is none, or the file is broken or too big.
    func last() -> CrashReport? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int,
              size <= Self.maxFileBytes, let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(CrashReport.self, from: data)
    }
}

// MARK: - Asking and showing

extension Assistant {
    /// "Make a problem note", said or typed. The note opens on screen, so the owner has to be there.
    func askForProblemNote() -> String {
        guard !DeviceLock.isLocked, UIApplication.shared.applicationState == .active else {
            return "Unlock your iPhone, open Alfred, and ask me again, master."
        }
        guard !pilotOpen, !pilotActive else { return "Close the pilot first, master, then ask me again." }
        guard consentPrompt == nil else { return "Answer my question first, master, then ask me again." }
        problemNoteAsked = true
        return "Here is the note, master. Nothing is sent unless you send it."
    }

    /// Whatever waited while the note was up can be shown now.
    func problemNoteClosed() {
        problemNoteOpen = false
        runWaiting()
    }
}

struct ProblemNoteView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var facts: ProblemFacts?
    @State private var words = ""
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Read it first, master. Nothing is sent unless you share or copy it.")
                        .font(.footnote).foregroundStyle(.secondary)
                    TextField("What went wrong? (your words)", text: $words, axis: .vertical)
                        .lineLimit(2...6)
                        .textFieldStyle(.roundedBorder)
                        .frame(minHeight: 44)
                        .accessibilityLabel("Your own words about the problem")
                    if words.count > ProblemNote.maxWords {
                        Text("Only the first \(ProblemNote.maxWords) letters of your words fit.").font(.footnote)
                    }
                    if let facts {
                        let note = ProblemNote.text(facts, words: words)
                        ShareLink(item: note) {
                            Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        Button {
                            UIPasteboard.general.string = note
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy", systemImage: "doc.on.doc").frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        Text(note).font(.footnote.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ProgressView("Writing the note").frame(maxWidth: .infinity)
                    }
                }
                .padding()
            }
            .navigationTitle("Problem note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onChange(of: words) { _, _ in copied = false }
        }
        .onAppear { Assistant.shared.problemNoteOpen = true }
        .task { facts = await ProblemNote.full() }
    }
}
