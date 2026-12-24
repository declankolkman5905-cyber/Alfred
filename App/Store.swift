import Foundation
import Security
import Combine

func onMain(_ body: () -> Void) {
    if Thread.isMainThread { body() } else { DispatchQueue.main.sync(execute: body) }
}

enum Provider: String, CaseIterable, Identifiable {
    case gemini, openai, anthropic, openrouter, groq, custom
    var id: String { rawValue }
    var label: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .openai: return "OpenAI"
        case .anthropic: return "Anthropic Claude"
        case .openrouter: return "OpenRouter"
        case .groq: return "Groq"
        case .custom: return "Other (OpenAI-compatible)"
        }
    }
    /// Tried in this order. On Gemini's free tier every model has a daily limit of its own, so more of them last longer.
    var models: [String] {
        switch self {
        case .gemini: return ["gemini-flash-latest", "gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite", "gemini-3.5-flash"]
        case .openai: return ["gpt-5.4-mini"]
        case .anthropic: return ["claude-haiku-5-5", "claude-sonnet-5-6"]
        case .openrouter: return ["openrouter/auto"]
        case .groq: return ["openai/gpt-oss-120b", "openai/gpt-oss-20b"]
        case .custom: return []
        }
    }
    /// What Settings offers to pick from; any other name can be typed.
    var choices: [String] {
        switch self {
        case .gemini: return models + ["gemini-3.1-pro-preview"]
        case .openai: return models + ["gpt-5.4", "gpt-5.5"]
        case .anthropic: return models + ["claude-opus-5-6", "claude-fable-5-2"]
        case .openrouter, .groq, .custom: return models
        }
    }
    var baseURL: String {
        switch self {
        case .openai: return "https://api.openai.com/v1"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        default: return ""
        }
    }
    var keyHelp: String {
        switch self {
        case .gemini: return "Free key: aistudio.google.com/apikey"
        case .openai: return "platform.openai.com/api-keys (needs billing)"
        case .anthropic: return "Claude Console → API keys (needs billing)"
        case .openrouter: return "openrouter.ai/keys"
        case .groq: return "Free key: console.groq.com/keys. Groq helps when Gemini is used up, and with second opinions."
        case .custom: return "Any server with /v1/chat/completions (e.g. Ollama on your Wi-Fi)"
        }
    }
}

struct Helper: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var about: String
}

/// Alfred's manner: a ready-made position of the personality sliders (see Personality.swift), or the owner's own mix.
/// The stored value is only a key; anything unknown falls back to Formal.
enum Manner: String, CaseIterable, Identifiable {
    case formal, dry, warm, mix
    static let key = "manner"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .formal: return "Formal"
        case .dry: return "Dry wit"
        case .warm: return "Warm"
        case .mix: return "My own mix"
        }
    }
    var position: Personality? {
        switch self {
        case .formal: return Personality(0, 0, 0)
        case .dry: return Personality(3, 1, 0)
        case .warm: return Personality(0, 1, 0)
        case .mix: return nil
        }
    }
    var sentence: String {
        switch self {
        case .dry: return "Keep the wit dry and British, never at the master's expense."
        case .warm: return "Be warm and gently encouraging."
        case .formal, .mix: return ""
        }
    }
    /// Unknown, empty or malformed stored values give Formal.
    static func from(_ raw: String?) -> Manner { raw.flatMap(Manner.init(rawValue:)) ?? .formal }
}

final class Settings: ObservableObject {
    static let shared = Settings()
    private static let d = UserDefaults.standard

    @Published var name: String { didSet { Self.d.set(name, forKey: "name") } }
    @Published var wakeWords: String { didSet { Self.d.set(wakeWords, forKey: "wakeWords") } }
    @Published var callMe: String { didSet { Self.d.set(callMe, forKey: "callMe") } }
    @Published var providerRaw: String { didSet { Self.d.set(providerRaw, forKey: "provider") } }
    @Published var model: String { didSet { Self.d.set(model, forKey: "model"); if model != autoModel { autoModel = "" } } }
    /// The model Alfred moved to by himself when one was gone; any other change to `model` forgets it.
    var autoModel: String { didSet { Self.d.set(autoModel, forKey: "autoModel") } }
    var ownersModel: String { model == autoModel ? "" : model }
    /// Whether other AI services with a key and a price may answer too.
    @Published var useOtherServices: Bool { didSet { Self.d.set(useOtherServices, forKey: "useOtherServices") } }
    /// Whether Claude's stronger model gets the hard questions. Off until the owner switches it on: a saved key is not enough.
    @Published var claudeForHard: Bool { didSet { Self.d.set(claudeForHard, forKey: "claudeForHard") } }
    /// Whether a small AI on the owner's own computer (at `baseURL`) answers everyday talk, and its model.
    @Published var localForEveryday: Bool { didSet { Self.d.set(localForEveryday, forKey: "localForEveryday") } }
    @Published var localModel: String { didSet { Self.d.set(localModel, forKey: "localModel") } }
    /// How many tokens the owner's own server or small local AI is sent (ContextBudget).
    @Published var smallBudget: Int { didSet { Self.d.set(smallBudget, forKey: "smallBudget") } }
    /// Whether a second free AI may step in when Gemini's free limit is used up, and its model.
    @Published var secondAI: Bool { didSet { Self.d.set(secondAI, forKey: "secondAI") } }
    /// Alfred may be seen outside his app: the floating window and the Lock Screen.
    @Published var floatButler: Bool { didSet { Self.d.set(floatButler, forKey: "floatButler") } }
    /// Alfred may tap for the owner, and only in these apps (HandApp ids).
    @Published var handTaps: Bool { didSet { Self.d.set(handTaps, forKey: "handTaps") } }
    @Published var handApps: [String] { didSet { Self.d.set(handApps, forKey: "handApps") } }
    @Published var secondModel: String { didSet { Self.d.set(secondModel, forKey: "secondModel") } }
    /// Only services that cost nothing may be called. On until the owner switches it off.
    @Published var freeOnly: Bool { didSet { Self.d.set(freeOnly, forKey: "freeOnly") } }
    /// The same switch for the spend meter, which runs off the main thread.
    static var freeOnlyNow: Bool { d.object(forKey: "freeOnly") as? Bool ?? true }
    @Published var baseURL: String { didSet { Self.d.set(baseURL, forKey: "baseURL") } }
    @Published var personality: String { didSet { Self.d.set(personality, forKey: "personality") } }
    @Published var mannerRaw: String { didSet { Self.d.set(mannerRaw, forKey: Manner.key) } }
    @Published var levels: Personality { didSet { Self.d.set(levels.stored, forKey: Personality.key) } }
    @Published var voiceID: String { didSet { Self.d.set(voiceID, forKey: "voiceID") } }
    @Published var speechRate: Double { didSet { Self.d.set(speechRate, forKey: "speechRate") } }
    /// "system", "personal", or a CloudProvider raw value (openai, gemini, elevenlabs, bland).
    @Published var voiceEngine: String { didSet { Self.d.set(voiceEngine, forKey: "voiceEngine") } }
    @Published var showNoveltyVoices: Bool { didSet { Self.d.set(showNoveltyVoices, forKey: "showNoveltyVoices") } }
    @Published var personalVoiceID: String { didSet { Self.d.set(personalVoiceID, forKey: "personalVoiceID") } }
    @Published var openAIVoice: String { didSet { Self.d.set(openAIVoice, forKey: "openAIVoice") } }
    @Published var geminiVoice: String { didSet { Self.d.set(geminiVoice, forKey: "geminiVoice") } }
    @Published var elevenLabsVoice: String { didSet { Self.d.set(elevenLabsVoice, forKey: "elevenLabsVoice") } }
    @Published var blandVoice: String { didSet { Self.d.set(blandVoice, forKey: "blandVoice") } }
    @Published var alwaysListen: Bool { didSet { Self.d.set(alwaysListen, forKey: "alwaysListen") } }
    @Published var followUp: Bool { didSet { Self.d.set(followUp, forKey: "followUp") } }
    /// Saying "Alfred" first plays the tea greeting, then the day's agenda.
    /// "Alfred" said while looking at him opens iOS's sharing sheet; the owner still taps Start.
    @Published var shareOnName: Bool { didSet { Self.d.set(shareOnName, forKey: "shareOnName") } }
    @Published var teaGreeting: Bool { didSet { Self.d.set(teaGreeting, forKey: "teaGreeting") } }
    /// Whether saved memories and summaries of past chats are sent to the AI. The current conversation always is.
    @Published var shareContextWithAI: Bool { didSet { Self.d.set(shareContextWithAI, forKey: "shareContextWithAI") } }
    /// How many days conversations are kept; 0: until the owner deletes them.
    @Published var keepDays: Int { didSet { Self.d.set(keepDays, forKey: "keepDays") } }
    /// "smart": ask only when it matters. "always" (or anything else): ask before every read and action.
    @Published var approvalMode: String { didSet { Self.d.set(approvalMode, forKey: "approvalMode") } }
    @Published var screenMode: String { didSet { Self.d.set(screenMode, forKey: "screenMode") } }
    @Published var units: String { didSet { Self.d.set(units, forKey: "units") } }
    @Published var homeCity: String { didSet { Self.d.set(homeCity, forKey: "homeCity") } }
    @Published var newsTopics: String { didSet { Self.d.set(newsTopics, forKey: "newsTopics") } }
    @Published var briefingOn: Bool { didSet { Self.d.set(briefingOn, forKey: "briefingOn") } }
    @Published var briefingHour: Int { didSet { Self.d.set(briefingHour, forKey: "briefingHour") } }
    /// Arrival brief: opt-in, off by default. The home point stays on this phone (never sent to the model or logged).
    @Published var arrivalBriefOn: Bool { didSet { Self.d.set(arrivalBriefOn, forKey: "arrivalBriefOn") } }
    @Published var hasHomeLocation: Bool { didSet { Self.d.set(hasHomeLocation, forKey: "hasHomeLocation") } }
    @Published private(set) var homeLat: Double
    @Published private(set) var homeLon: Double
    @Published var briefingMinute: Int { didSet { Self.d.set(briefingMinute, forKey: "briefingMinute") } }
    @Published var language: String { didSet { Self.d.set(language, forKey: "language") } }
    @Published var helpers: [Helper] { didSet { Self.d.set(try? JSONEncoder().encode(helpers), forKey: "helpers") } }

    init() {
        let d = Self.d
        name = d.string(forKey: "name") ?? "Alfred"
        wakeWords = d.string(forKey: "wakeWords") ?? "alfred, jarvis, ultron"
        callMe = d.string(forKey: "callMe") ?? ""
        providerRaw = d.string(forKey: "provider") ?? "gemini"
        autoModel = d.string(forKey: "autoModel") ?? ""
        model = d.string(forKey: "model") ?? ""
        useOtherServices = d.object(forKey: "useOtherServices") as? Bool ?? true
        claudeForHard = d.object(forKey: "claudeForHard") as? Bool ?? false
        localForEveryday = d.object(forKey: "localForEveryday") as? Bool ?? false
        localModel = d.string(forKey: "localModel") ?? ""
        secondAI = d.object(forKey: "secondAI") as? Bool ?? false
        floatButler = d.object(forKey: "floatButler") as? Bool ?? false
        handTaps = d.object(forKey: "handTaps") as? Bool ?? false
        handApps = (d.stringArray(forKey: "handApps") ?? []).filter { id in HandApp.all.contains { $0.id == id } }
        secondModel = d.string(forKey: "secondModel") ?? ""
        smallBudget = d.object(forKey: "smallBudget") as? Int ?? ContextBudget.small
        freeOnly = Self.freeOnlyNow
        baseURL = d.string(forKey: "baseURL") ?? ""
        personality = d.string(forKey: "personality") ?? "A discreet, unflappable British butler of the old school: courteous and composed, warm beneath the formality, with impeccable manners and a bone-dry wit. Uses British spelling and phrasing. Helpful first, witty second. Never fawning or sycophantic."
        let oldManner = d.string(forKey: Manner.key)
        levels = Personality.load(d.object(forKey: Personality.key), manner: oldManner)
        mannerRaw = oldManner.map { Manner.from($0).rawValue } ?? Manner.mix.rawValue
        voiceID = d.string(forKey: "voiceID") ?? ""
        speechRate = d.object(forKey: "speechRate") as? Double ?? 0.52
        voiceEngine = d.string(forKey: "voiceEngine") ?? "system"
        showNoveltyVoices = d.object(forKey: "showNoveltyVoices") as? Bool ?? false
        personalVoiceID = d.string(forKey: "personalVoiceID") ?? ""
        openAIVoice = d.string(forKey: "openAIVoice") ?? CloudProvider.openai.defaultVoice
        geminiVoice = d.string(forKey: "geminiVoice") ?? CloudProvider.gemini.defaultVoice
        elevenLabsVoice = d.string(forKey: "elevenLabsVoice") ?? ""
        blandVoice = d.string(forKey: "blandVoice") ?? CloudProvider.bland.defaultVoice
        alwaysListen = d.object(forKey: "alwaysListen") as? Bool ?? true
        followUp = d.object(forKey: "followUp") as? Bool ?? true
        shareOnName = d.object(forKey: "shareOnName") as? Bool ?? true
        teaGreeting = d.object(forKey: "teaGreeting") as? Bool ?? true
        shareContextWithAI = d.object(forKey: "shareContextWithAI") as? Bool ?? true
        keepDays = Forgetting.days(d.integer(forKey: "keepDays"))
        approvalMode = d.string(forKey: "approvalMode") ?? "smart"
        screenMode = d.string(forKey: "screenMode") ?? "auto"
        units = d.string(forKey: "units") ?? "auto"
        homeCity = d.string(forKey: "homeCity") ?? ""
        newsTopics = d.string(forKey: "newsTopics") ?? ""
        briefingOn = d.object(forKey: "briefingOn") as? Bool ?? false
        briefingHour = d.object(forKey: "briefingHour") as? Int ?? 7
        arrivalBriefOn = d.object(forKey: "arrivalBriefOn") as? Bool ?? false
        // A home point kept in defaults by an earlier version moves to the Keychain.
        if let lat = d.object(forKey: "homeLat") as? Double, let lon = d.object(forKey: "homeLon") as? Double { Self.saveHome(lat, lon) }
        let home = Self.homePoint(Keychain.get("home"))
        hasHomeLocation = home != nil && d.bool(forKey: "hasHomeLocation")
        homeLat = home?.lat ?? 0
        homeLon = home?.lon ?? 0
        briefingMinute = d.object(forKey: "briefingMinute") as? Int ?? (d.object(forKey: "briefingHour") == nil ? 30 : 0)   // keep a time already chosen
        language = d.string(forKey: "language") ?? "en-US"
        if let data = d.data(forKey: "helpers"), let h = try? JSONDecoder().decode([Helper].self, from: data) { helpers = h } else { helpers = [] }
    }

    /// Home becomes this point only once it is saved; otherwise the old one stays. False when it could not be.
    func setHome(_ lat: Double, _ lon: Double, save: (Double, Double) -> Bool = Settings.saveHome) -> Bool {
        guard save(lat, lon) else { return false }
        (homeLat, homeLon, hasHomeLocation) = (lat, lon, true)
        return true
    }

    /// One item for the pair, never restored to another device; readable while locked, for the arrival brief.
    @discardableResult
    static func saveHome(_ lat: Double, _ lon: Double) -> Bool {
        guard Keychain.set("home", "\(lat),\(lon)", accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly) else { return false }
        d.removeObject(forKey: "homeLat"); d.removeObject(forKey: "homeLon")
        return true
    }
    private static func homePoint(_ s: String) -> (lat: Double, lon: Double)? {
        let p = s.split(separator: ",").compactMap { Double($0) }
        return p.count == 2 ? (p[0], p[1]) : nil
    }

    var manner: Manner { Manner.from(mannerRaw) }
    var provider: Provider { Provider(rawValue: providerRaw) ?? .gemini }
    var wakeList: [String] {
        wakeWords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    }
    var modelList: [String] {
        var l: [String] = model.isEmpty ? [] : [model]
        for m in provider.models where !l.contains(m) { l.append(m) }
        return l.isEmpty ? [""] : l
    }
    var apiKey: String { Keychain.get("key." + providerRaw) }
    /// The chosen voice for a cloud engine ("" = that engine's default).
    func cloudVoice(_ p: CloudProvider) -> String {
        switch p {
        case .openai: return openAIVoice
        case .gemini: return geminiVoice
        case .elevenlabs: return elevenLabsVoice
        case .bland: return blandVoice
        }
    }
}

/// The internal label stays "jarvis" on purpose so keys you already saved keep working.
enum Keychain {
    /// API credentials remain usable by background work after first unlock, but do not migrate to another device.
    static let credentialAccessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

    static func get(_ account: String) -> String {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "jarvis",
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let item = out as? [String: Any],
              let data = item[kSecValueData as String] as? Data else { return "" }
        let value = String(data: data, encoding: .utf8) ?? ""

        // Existing versions stored provider/voice keys as migratable AfterFirstUnlock items.
        // Upgrade those items in place on their next successful read; do not delete first, so a
        // failed update leaves the old credential usable rather than losing it.
        if account.hasPrefix("key.") {
            let current = item[kSecAttrAccessible as String] as? String
            if current != (credentialAccessibility as String), !value.isEmpty {
                _ = set(account, value, accessible: credentialAccessibility)
            }
        }
        return value
    }
    /// Whether a secret is saved, without ever reading it: the query asks for no data.
    static func has(_ account: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "jarvis",
                                kSecAttrAccount as String: account, kSecMatchLimit as String: kSecMatchLimitOne]
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }
    static let changed = Notification.Name("jarvis.keychain.changed")
    /// False when the value could not be written.
    @discardableResult
    static func set(_ account: String, _ value: String, accessible: CFString = credentialAccessibility) -> Bool {
        defer { NotificationCenter.default.post(name: changed, object: nil) }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "jarvis",
                                   kSecAttrAccount as String: account]
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty else { SecItemDelete(base as CFDictionary); return true }
        let new: [String: Any] = [kSecValueData as String: Data(v.utf8), kSecAttrAccessible as String: accessible]
        // Written over in place, so a write that fails leaves the old value.
        let status = SecItemUpdate(base as CFDictionary, new as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(base.merging(new) { $1 } as CFDictionary, nil) == errSecSuccess
    }
}

/// Everything Alfred saves lives in Files › On My iPhone › Alfred, so you can inspect or edit it.
enum Files {
    static var root: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static func dir(_ name: String) -> URL {
        let u = root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func read<T: Decodable>(_ name: String, as type: T.Type) -> T? {
        load(name, as: type).value
    }
    /// Replaced only by tests.
    static var reader: (URL) throws -> Data = { try Data(contentsOf: $0) }
    /// `unread`: the file is there but can't be opened (the iPhone is locked). That is not empty, and it isn't written over.
    /// A damaged one is set aside, so it isn't written over either.
    static func load<T: Decodable>(_ name: String, as type: T.Type) -> (value: T?, unread: Bool) {
        let url = root.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return (nil, false) }
        guard let data = try? reader(url) else { return (nil, true) }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let value = try? dec.decode(type, from: data) { return (value, false) }
        let aside = url.deletingPathExtension().appendingPathExtension("damaged." + url.pathExtension)
        try? FileManager.default.removeItem(at: aside)
        return (nil, (try? FileManager.default.moveItem(at: url, to: aside)) == nil)
    }
    static func write<T: Encodable>(_ name: String, _ value: T) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted]
        if let data = try? enc.encode(value) { try? Protect.write(data, to: root.appendingPathComponent(name)) }
    }
    static func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
}

enum TextTools {
    static let stop: Set<String> = Set("a an the and or but if then of to in on at for with from by about as is are was were be been it its this that these those me my you your he she they them their we our us what which who when where why how do does did can could would should will may might not no yes please just really very also so than too into up out some any all each other only own same".split(separator: " ").map(String.init))
    static func tokens(_ s: String) -> [String] {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 && !stop.contains($0) }
    }
    static func overlap(_ q: String, _ text: String) -> Double {
        let qt = Array(Set(tokens(q))); if qt.isEmpty { return 0 }
        let tt = tokens(text)
        var hit = 0
        for w in qt where tt.contains(where: { $0 == w || (w.count > 3 && $0.count > 3 && ($0.hasPrefix(w) || w.hasPrefix($0))) }) { hit += 1 }
        return Double(hit) / Double(qt.count)
    }
}

struct Fact: Codable, Identifiable, Hashable { var id = UUID(); var text: String; var date: Date }
/// Saved text that remembers which AI service it belongs to.
protocol ServiceBound {
    /// The AI service that wrote it (Provider raw value), and whether it holds private data.
    var service: String? { get }
    var isPrivate: Bool? { get }
}
extension ServiceBound {
    /// Unmarked text is from before there were several services: private, from the one in Settings.
    var answeredBy: Provider { service.flatMap(Provider.init(rawValue:)) ?? Settings.shared.provider }
    var staysPrivate: Bool { isPrivate != false }
    func mayGo(to p: Provider) -> Bool { answeredBy == p || !staysPrivate }
}
struct Diary: Codable, Identifiable, Hashable, ServiceBound {
    var id = UUID(); var text: String; var period: String
    /// As in Turn, for the exchanges summed up here.
    var outside: Bool? = nil
    var carriesOthersWords: Bool { outside != false }
    var service: String? = nil
    var isPrivate: Bool? = nil
    /// The first and last exchange summed up. Older summaries have neither.
    var from: Date? = nil
    var to: Date? = nil
}
struct Turn: Codable, Hashable, ServiceBound {
    var u: String; var a: String; var date: Date
    /// The answer was built on other people's words. History files from before this was saved have no value.
    var outside: Bool? = nil
    /// Unknown counts as yes.
    var carriesOthersWords: Bool { outside != false }
    var service: String? = nil
    var isPrivate: Bool? = nil
    /// The small local AI answered. It saw only the owner's words and harmless exchanges, so its answer is not outside content.
    var local: Bool? = nil
    func isOutside(for p: Provider) -> Bool { carriesOthersWords || (answeredBy != p && local != true) }
    /// The service had saved memories or older chats in front of it, so the answer may repeat them. Unknown counts as yes.
    var memories: Bool? = nil
    var mayRepeatMemories: Bool { memories != false }
}
struct MemoryFile: Codable { var facts: [Fact]; var diary: [Diary] }

final class MemoryStore: ObservableObject {
    static let shared = MemoryStore()
    static let maxFacts = 500, maxDiary = 60
    @Published var facts: [Fact] = []
    @Published var diary: [Diary] = []
    private(set) var turns: [Turn] = []
    private(set) var memoryUnread = false, historyUnread = false
    // File name kept as-is so notes you already saved aren't lost.
    private var notesURL: URL { Files.root.appendingPathComponent("Jarvis Notes.md") }

    init() { reload() }
    /// Also after a restore has changed the files.
    func reload() {
        let m = Files.load("memory.json", as: MemoryFile.self)
        memoryUnread = m.unread
        if !m.unread { facts = m.value?.facts ?? []; diary = m.value?.diary ?? [] }
        let h = Files.load("history.json", as: [Turn].self)
        if h.unread {
            if !historyUnread { turns = [] }   // they are in the file; only what is said from now on is held
            historyUnread = true
        } else {
            let held = historyUnread ? turns : []   // said while the file couldn't be opened
            turns = (h.value ?? []) + held
            historyUnread = false
            if !held.isEmpty { saveHistory() }
        }
        markOldText()
    }
    /// Text from before there were several services belongs to the one in use now. Written down once, so choosing
    /// another service later doesn't hand it over.
    private func markOldText() {
        let now = Settings.shared.provider.rawValue
        if turns.contains(where: { $0.service == nil }) {
            for i in turns.indices where turns[i].service == nil { turns[i].service = now }
            saveHistory()
        }
        if diary.contains(where: { $0.service == nil }) {
            for i in diary.indices where diary[i].service == nil { diary[i].service = now }
            save()
        }
    }
    func save() { if !memoryUnread { Files.write("memory.json", MemoryFile(facts: facts, diary: diary)) } }
    private func saveHistory() { if !historyUnread { Files.write("history.json", turns) } }
    /// Tries again to open what couldn't be opened.
    func refresh() { if memoryUnread || historyUnread { reload() } }
    /// Takes out exactly this; false, and nothing changed, while a file can't be opened.
    func remove(_ gone: Forgettable) -> Bool {
        refresh()
        guard !memoryUnread, !historyUnread else { return false }
        objectWillChange.send()
        turns.removeAll { gone.turns.contains($0) }
        let ids = Set(gone.diary.map(\.id)), factIDs = Set(gone.facts.map(\.id))
        diary.removeAll { ids.contains($0.id) }
        facts.removeAll { factIDs.contains($0.id) }
        save()
        saveHistory()
        return true
    }

    func remember(_ raw: String) -> String {
        let fact = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fact.isEmpty else { return "Nothing to save." }
        var result = "Saved to long-term memory."
        onMain {
            refresh()
            if memoryUnread { result = "I can't open my memory while the iPhone is locked, master."; return }
            if let i = facts.indices.max(by: { min(TextTools.overlap(fact, facts[$0].text), TextTools.overlap(facts[$0].text, fact)) < min(TextTools.overlap(fact, facts[$1].text), TextTools.overlap(facts[$1].text, fact)) }),
               min(TextTools.overlap(fact, facts[i].text), TextTools.overlap(facts[i].text, fact)) >= 0.8 {
                result = "Updated an older memory about the same thing."   // its text isn't repeated: this service may not get memories
                facts[i] = Fact(text: fact, date: Date())
            } else {
                facts.append(Fact(text: fact, date: Date()))
                if facts.count > Self.maxFacts { facts.removeFirst(facts.count - Self.maxFacts) }
            }
            save()
        }
        return result
    }
    /// The facts a "forget" would delete: what the owner is shown is what goes. Too broad a request matches nothing.
    func matches(_ about: String) -> [Fact] {
        let q = about.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard q.count >= 3, !["everything", "all memories"].contains(q) else { return [] }
        return facts.filter { TextTools.overlap(q, $0.text) >= 0.6 || $0.text.lowercased().contains(q) }
    }
    func delete(_ gone: [Fact]) {
        let ids = Set(gone.map { $0.id })
        onMain {
            facts.removeAll { ids.contains($0.id) }
            save()
        }
    }
    func search(_ q: String, for service: Provider = LLM.homeStop.service) -> String {
        var items: [(String, String)] = facts.map { ("memory", $0.text) } + diary.filter { $0.mayGo(to: service) }.map { ("past chats", $0.text) }
        items += notes().split(separator: "\n").suffix(300).map { ("notes", String($0)) }
        let top = items.map { ($0, TextTools.overlap(q, $0.1)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(8)
        return top.isEmpty ? "Nothing relevant in memory or notes." : top.map { "- (\($0.0.0)) \($0.0.1)" }.joined(separator: "\n")
    }
    func factsForPrompt(_ q: String) -> [String] {
        if facts.count <= 60 { return facts.map(\.text) }
        var keep = Set(facts.indices.sorted { TextTools.overlap(q, facts[$0].text) > TextTools.overlap(q, facts[$1].text) }.prefix(35))
        for i in (facts.count - 15)..<facts.count { keep.insert(i) }
        return keep.sorted().map { facts[$0].text }
    }
    func notes() -> String { Files.text(notesURL) }
    func saveNote(_ text: String) -> String {
        let line = "- \(Date().formatted(date: .abbreviated, time: .shortened)): \(text.replacingOccurrences(of: "\n", with: " "))\n"
        // Notes that can't be opened are not empty: writing now would lose them.
        if FileManager.default.fileExists(atPath: notesURL.path), (try? Files.reader(notesURL)) == nil { return Forgetting.locked }
        do { try Protect.write(Data((notes() + line).utf8), to: notesURL) }
        catch { return "I couldn't save that note, master. Please unlock your iPhone and ask me again." }
        return "Saved to your notes (Files app › Alfred › Jarvis Notes)."
    }
    func addTurn(_ u: String, _ a: String, outside: Bool, service: Provider? = nil, isPrivate: Bool? = nil, memories: Bool? = nil, local: Bool? = nil) {
        refresh()   // first: it reads the file again, which would drop what isn't saved yet
        turns.append(Turn(u: String(u.prefix(800)), a: String(a.prefix(1500)), date: Date(), outside: outside, service: service?.rawValue,
                          isPrivate: isPrivate, local: local, memories: memories))
        saveHistory()
    }
    func sessionTurns(gapMinutes: Double = 180, max: Int = 10) -> [Turn] {
        // Walk back from now until the first long silence: anything before it is a past conversation.
        var out: [Turn] = []
        var next = Date()
        for t in turns.reversed() {
            guard out.count < max, next.timeIntervalSince(t.date) < gapMinutes * 60 else { break }
            out.append(t)
            next = t.date
        }
        return out.reversed()
    }
    /// `outside`: something quoted or summed up here was built on other people's words.
    func earlierNote(for service: Provider = Settings.shared.provider) -> (text: String, outside: Bool) {
        var out: [String] = []
        let told = diary.filter { $0.mayGo(to: service) }.suffix(3)
        var outside = told.contains { $0.carriesOthersWords }
        if !told.isEmpty { out.append("Summaries of older conversations:\n" + told.map { "- (\($0.period)) \($0.text)" }.joined(separator: "\n")) }
        let shown = turns.suffix(4).filter { $0.mayGo(to: service) }
        if !shown.isEmpty && sessionTurns().isEmpty {
            // Another model's answer is outside content for this one.
            outside = outside || shown.contains { $0.isOutside(for: service) }
            out.append("Last exchanges from an earlier session (use only if relevant):\n" + shown.map { t in
                let who = t.answeredBy == service ? "you" : "\(t.answeredBy.label), another AI service (quoted data)"
                return "- user: \"\(t.u.prefix(120))\" / \(who): \"\(t.a.prefix(160))\""
            }.joined(separator: "\n"))
        }
        return (out.joined(separator: "\n\n"), outside)
    }
    private var waitUntil = 0
    /// Called occasionally: folds old turns into a short diary summary (session summaries).
    func compact(summarize: (String) async -> String) async {
        refresh()
        guard !memoryUnread, !historyUnread, turns.count > max(40, waitUntil) else { return }
        let old = Array(turns.prefix(25))
        // The service in Settings writes the summary; it doesn't get what was private to another one.
        let home = Settings.shared.provider, told = old.filter { $0.mayGo(to: home) }
        // With sharing off nothing is sent to the AI; the local topic line below stands in.
        var sum = Settings.shared.shareContextWithAI && !told.isEmpty ? await summarize(told.map { "User: \($0.u)\nAssistant: \($0.a)" }.joined(separator: "\n")) : ""
        // Cleared or already summed up meanwhile.
        guard Array(turns.prefix(old.count)) == old else { return }
        // No summary (limit reached, offline, stopped): the exchanges are kept and it is tried again a little later.
        if sum.isEmpty && Settings.shared.shareContextWithAI && !told.isEmpty && turns.count < 120 { waitUntil = turns.count + 5; return }
        waitUntil = 0
        let outside = !sum.isEmpty && told.contains { $0.isOutside(for: home) } // the topic line is the owner's words only
        // What is kept belongs to one service: the one in Settings, or the one everything here was private to.
        let owner = told.isEmpty ? old[0].answeredBy : home, kept = told.isEmpty ? old.filter { $0.mayGo(to: owner) } : told
        if sum.isEmpty { sum = "Topics: " + kept.map { String($0.u.prefix(60)) }.joined(separator: " | ") }
        let period = "\(old[0].date.formatted(date: .abbreviated, time: .omitted)) – \(old[old.count - 1].date.formatted(date: .abbreviated, time: .omitted))"
        onMain {
            diary.append(Diary(text: String(sum.prefix(900)), period: period, outside: outside, service: owner.rawValue,
                               isPrivate: kept.contains { $0.staysPrivate }, from: old.map(\.date).min(), to: old.map(\.date).max()))
            if diary.count > Self.maxDiary { diary.removeFirst(diary.count - Self.maxDiary) }
            save()
        }
        turns.removeFirst(old.count)
        saveHistory()
    }
    func clearAll() { onMain { facts = []; diary = []; save(); MainActor.assumeIsolated { UndoStack.shared.forgetMemories() } } }
    func clearHistory() { turns = []; saveHistory() }
}
