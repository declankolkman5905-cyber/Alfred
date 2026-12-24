import Foundation
import CommonCrypto
import CryptoKit

/// Why a backup could not be made, opened or put in place. Fixed sentences: nothing from the file is ever in them.
enum BackupError: LocalizedError, Equatable {
    case notABackup, newer, cannotOpen, damaged, tooBig, notOld, ownFolder, inCloud, changed, notSaved, weakPassword, halfway, nothingEarlier

    var errorDescription: String? {
        switch self {
        case .notABackup: return "That is not one of my backups, master."
        case .newer: return "A newer Alfred made that backup, master. Please update me first."
        case .cannotOpen: return "I could not open it, master. Either the password is wrong or the file is damaged."
        case .damaged: return "Something in there is not as it should be, master, so I left everything as it was."
        case .tooBig: return "That is more than I can take in one file, master."
        case .notOld: return "I found nothing from an older Alfred there, master."
        case .ownFolder: return "That is my own folder, master. Everything in it is already here."
        case .inCloud: return "Part of that is still in iCloud, master. Please download it in Files, then try again."
        case .changed: return "Something changed while I was working, master, so I left everything as it was. Please try again."
        case .notSaved: return "I could not save it, master, so I left everything as it was."
        case .weakPassword: return "Please choose a backup password of at least \(Backup.minPassword) characters, master."
        case .halfway: return "I was interrupted, master. Please close me and open me again; I will put everything back."
        case .nothingEarlier: return "There is nothing earlier to put back, master."
        }
    }
}

// MARK: - What a backup holds

struct BackupFile: Codable, Equatable { var name: String; var text: String }

/// The home city and point, only when the owner ticks it.
struct BackupHome: Codable, Equatable { var city: String; var lat: Double?; var lon: Double? }

/// Settings that are safe to move. What Alfred may hear, see, send or spend is not here, and so can't be changed by a file:
/// Only free services, limits, Ask before acting, sharing of memories, the AI service, the voice service, the screen, the
/// microphone, the briefing and arrival switches.
struct BackupSettings: Codable, Equatable {
    var name, wakeWords, callMe, personality, manner, voiceID, openAIVoice, geminiVoice, elevenLabsVoice, blandVoice: String
    var units, newsTopics, language: String
    var speechRate: Double
    var showNoveltyVoices, teaGreeting: Bool
    var briefingHour, briefingMinute: Int
    var helpers: [Helper]
    /// The personality sliders; files from before they were saved have none.
    var levels: [Int]?

    init(_ s: Settings) {
        (name, wakeWords, callMe, personality, manner) = (s.name, s.wakeWords, s.callMe, s.personality, s.manner.rawValue)
        (voiceID, openAIVoice, geminiVoice, elevenLabsVoice, blandVoice) = (s.voiceID, s.openAIVoice, s.geminiVoice, s.elevenLabsVoice, s.blandVoice)
        (units, newsTopics, language) = (s.units, s.newsTopics, s.language)
        speechRate = s.speechRate.isFinite ? min(max(s.speechRate, 0), 1) : 0.52
        (showNoveltyVoices, teaGreeting) = (s.showNoveltyVoices, s.teaGreeting)
        (briefingHour, briefingMinute) = (min(max(s.briefingHour, 0), 23), min(max(s.briefingMinute, 0), 59))
        helpers = s.helpers
        levels = s.levels.stored
    }

    func apply(to s: Settings) {
        (s.name, s.wakeWords, s.callMe, s.personality, s.mannerRaw) = (name, wakeWords, callMe, personality, Manner.from(manner).rawValue)
        // Without sliders in the file the manner's name sets them, so that the two agree.
        if let levels, levels.count == 3 { s.levels = Personality.load(levels, manner: manner) } else { s.choose(Manner.from(manner)) }
        (s.voiceID, s.openAIVoice, s.geminiVoice, s.elevenLabsVoice, s.blandVoice) = (voiceID, openAIVoice, geminiVoice, elevenLabsVoice, blandVoice)
        (s.units, s.newsTopics, s.language) = (units, newsTopics, language)
        s.speechRate = speechRate
        (s.showNoveltyVoices, s.teaGreeting) = (showNoveltyVoices, teaGreeting)
        (s.briefingHour, s.briefingMinute) = (briefingHour, briefingMinute)
        s.helpers = helpers
    }
}

/// A part that is nil was not in the file, and stays as it is on this iPhone.
struct BackupContents: Codable, Equatable {
    var made = Date()
    var facts: [Fact]?
    var diary: [Diary]?
    var turns: [Turn]?
    var notes: String?
    var reports: [BackupFile]?
    var agents: [BackupFile]?
    var log: [ActionLogEntry]?
    var settings: BackupSettings?
    var home: BackupHome?
    /// Files that could not be read as text and are not in here.
    var skipped: Int?

    /// Changes every free text, for taking out keys that were pasted into a chat or a note.
    mutating func rewrite(_ f: (String) -> String) {
        facts = facts?.map { var x = $0; x.text = f(x.text); return x }
        diary = diary?.map { var x = $0; x.text = f(x.text); return x }
        turns = turns?.map { var x = $0; x.u = f(x.u); x.a = f(x.a); return x }
        notes = notes.map(f)
        reports = reports?.map { BackupFile(name: f($0.name), text: f($0.text)) }
        agents = agents?.map { BackupFile(name: f($0.name), text: f($0.text)) }
        home = home.map { var x = $0; x.city = f(x.city); return x }
        guard var s = settings else { return }
        for path in [\BackupSettings.name, \.wakeWords, \.callMe, \.personality, \.voiceID, \.openAIVoice, \.geminiVoice,
                     \.elevenLabsVoice, \.blandVoice, \.units, \.newsTopics, \.language] { s[keyPath: path] = f(s[keyPath: path]) }
        s.helpers = s.helpers.map { var x = $0; x.name = f(x.name); x.about = f(x.about); return x }
        settings = s
    }

    /// What the owner sees before anything is written.
    var counts: [(String, Int)] {
        let lines = notes.map { $0.split(separator: "\n").count }
        let all: [(String, Int?)] = [("Memories", facts?.count), ("Chat summaries", diary?.count), ("Exchanges", turns?.count), ("Notes", lines),
                                     ("Reports", reports?.count), ("Own agents", agents?.count),
                                     ("Helper shortcuts", settings?.helpers.count), ("Action log lines", log?.count)]
        return all.compactMap { name, n in n.map { (name, $0) } }
    }
}

enum Backup {
    static let fileExtension = "alfredbackup"
    static let maxBytes = 64_000_000
    /// Text files together; the rest of `maxBytes` is for the way JSON writes them.
    static let maxTextBytes = 32_000_000

    static func fileName(_ date: Date = Date(), in zone: TimeZone = .current) -> String {
        "Alfred \(date.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day())).\(fileExtension)"   // the owner's day
    }

    // MARK: - The locked file
    // "ALFREDBK", version (2 bytes), rounds (4), salt (16), nonce (12); then the text and its tag. Everything before the text is
    // authenticated with it, so no byte can change unseen.
    private static let magic = Data("ALFREDBK".utf8)
    static let version: UInt16 = 1
    static let rounds: UInt32 = 600_000
    static let headerBytes = 42
    /// Backups are portable encrypted files, so their password has no online retry limit.
    static let minPassword = 16
    /// Keep redacting saved credentials even when a test or provider issues a shorter key.
    static let minSecretLength = 8

    /// What is wrong with a new password, or nil.
    static func problem(_ password: String, _ again: String) -> String? {
        if password.precomposedStringWithCanonicalMapping.count < minPassword {
            return "Please use at least \(minPassword) characters, master."
        }
        return password == again ? nil : "The two passwords are not the same, master."
    }

    /// PBKDF2-HMAC-SHA256. Nil only if the system refuses.
    static func derive(_ password: String, salt: Data, rounds: UInt32) -> SymmetricKey? {
        let secret = Array(password.precomposedStringWithCanonicalMapping.utf8).map { Int8(bitPattern: $0) }   // the same letters from any keyboard
        var out = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret, secret.count, Array(salt), salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, &out, out.count)
        return status == Int32(kCCSuccess) ? SymmetricKey(data: out) : nil
    }

    static func seal(_ contents: BackupContents, password: String) throws -> Data {
        guard password.precomposedStringWithCanonicalMapping.count >= minPassword else { throw BackupError.weakPassword }
        try check(contents)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let plain = try encoder.encode(contents)
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        guard let key = derive(password, salt: salt, rounds: rounds) else { throw BackupError.notSaved }
        let nonce = AES.GCM.Nonce()
        let header = magic + bytes(version) + bytes(rounds) + salt + Data(nonce)
        let box = try AES.GCM.seal(plain, using: key, nonce: nonce, authenticating: header)
        let file = header + box.ciphertext + box.tag
        guard file.count <= maxBytes else { throw BackupError.tooBig }
        return file
    }

    /// Everything is checked here, before anyone can write any of it.
    static func open(_ file: Data, password: String, derive: (String, Data, UInt32) -> SymmetricKey? = { Backup.derive($0, salt: $1, rounds: $2) }) throws -> BackupContents {
        guard file.count <= maxBytes else { throw BackupError.tooBig }
        let file = Data(file)   // indices from 0
        guard file.starts(with: magic) else { throw BackupError.notABackup }
        guard file.count >= headerBytes + 16 else { throw BackupError.damaged }
        let made = file[8..<10].reduce(0) { $0 << 8 | UInt32($1) }, turns = file[10..<14].reduce(0) { $0 << 8 | UInt32($1) }
        guard made <= UInt32(version) else { throw BackupError.newer }
        // Fewer rounds would make the password easier to guess; a huge number would keep the phone busy for hours.
        guard made == UInt32(version), (rounds...5_000_000).contains(turns) else { throw BackupError.damaged }
        guard let key = derive(password, Data(file[14..<30]), turns) else { throw BackupError.cannotOpen }
        let plain: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: file[30..<headerBytes]), ciphertext: file[headerBytes..<(file.count - 16)], tag: file.suffix(16))
            plain = try AES.GCM.open(box, using: key, authenticating: file[..<headerBytes])
        } catch { throw BackupError.cannotOpen }
        return try decode(plain)
    }

    static func decode(_ plain: Data) throws -> BackupContents {
        guard let contents = try? decoder.decode(BackupContents.self, from: plain) else { throw BackupError.damaged }
        try check(contents)
        return contents
    }

    private static var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
    private static func bytes<T: FixedWidthInteger>(_ n: T) -> Data { withUnsafeBytes(of: n.bigEndian) { Data($0) } }

    // MARK: - The checks

    static func check(_ c: BackupContents) throws {
        func few(_ n: Int?, _ most: Int) throws { if let n, n > most { throw BackupError.tooBig } }
        func short(_ s: String, _ most: Int) throws { if s.utf8.count > most { throw BackupError.tooBig } }
        func sane(_ d: Date) throws {   // the years 2000 to 2100
            guard (946_684_800...4_102_444_800).contains(d.timeIntervalSince1970) else { throw BackupError.damaged }
        }
        // A service this version doesn't know would make private text look like the present service's own.
        func known(_ s: String?) throws { if let s, Provider(rawValue: s) == nil { throw BackupError.damaged } }

        try few(c.facts?.count, 5_000); try few(c.diary?.count, 1_000); try few(c.turns?.count, 20_000)
        try few(c.reports?.count, 5_000); try few(c.agents?.count, 500); try few(c.log?.count, ActionLogStore.maxEntries)
        try few(c.settings?.helpers.count, 500)
        guard (c.facts == nil) == (c.diary == nil) else { throw BackupError.damaged }   // they share a file
        try sane(c.made)
        for f in c.facts ?? [] { try short(f.text, 100_000); try sane(f.date) }
        for d in c.diary ?? [] { try short(d.text, 100_000); try short(d.period, 1_000); try known(d.service) }
        for t in c.turns ?? [] { try short(t.u, 100_000); try short(t.a, 100_000); try sane(t.date); try known(t.service) }
        for e in c.log ?? [] { try sane(e.time) }
        for files in [c.reports ?? [], c.agents ?? []] {
            var seen = Set<String>()
            // Capitals count: the iPhone keeps "planner.md" and "Planner.md" apart, and both must be able to go in.
            for f in files where !(goodName(f.name) && seen.insert(f.name).inserted) { throw BackupError.damaged }
        }
        let text = (c.notes?.utf8.count ?? 0) + ((c.reports ?? []) + (c.agents ?? [])).reduce(0) { $0 + $1.text.utf8.count }
        guard text <= maxTextBytes else { throw BackupError.tooBig }
        if let s = c.settings {
            for t in [s.name, s.wakeWords, s.callMe, s.personality, s.manner, s.voiceID, s.openAIVoice, s.geminiVoice, s.elevenLabsVoice,
                      s.blandVoice, s.units, s.newsTopics, s.language] + s.helpers.flatMap({ [$0.name, $0.about] }) { try short(t, 20_000) }
            guard (0...1).contains(s.speechRate), (0...23).contains(s.briefingHour), (0...59).contains(s.briefingMinute) else { throw BackupError.damaged }
        }
        if let h = c.home {
            try short(h.city, 1_000)
            guard (h.lat == nil) == (h.lon == nil), (-90...90).contains(h.lat ?? 0), (-180...180).contains(h.lon ?? 0) else { throw BackupError.damaged }
        }
    }

    /// A plain Markdown file name that stays in its folder.
    static func goodName(_ n: String) -> Bool {
        n.lowercased().hasSuffix(".md") && !n.hasPrefix(".") && n.utf8.count <= 255
            && !n.unicodeScalars.contains { $0 == "/" || $0 == ":" || CharacterSet.controlCharacters.contains($0) }
    }
    private static func same(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }

    // MARK: - Reading files

    /// The Markdown files of a folder; `skipped` counts those that are not readable text.
    private static func markdown(in folder: URL) throws -> (files: [BackupFile], skipped: Int) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        var out: [BackupFile] = [], skipped = 0, size = 0
        for u in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) {
            let name = u.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud") { throw BackupError.inCloud }
            guard u.pathExtension.lowercased() == "md" else { continue }
            // Not a link: that could point at anything.
            guard goodName(name), let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true else { skipped += 1; continue }
            size += v.fileSize ?? 0
            guard size <= maxTextBytes else { throw BackupError.tooBig }
            guard let text = try? String(contentsOf: u, encoding: .utf8) else { skipped += 1; continue }
            out.append(BackupFile(name: name, text: text))
        }
        return (out.sorted { $0.name < $1.name }, skipped)
    }

    private static func data(_ url: URL) throws -> Data? {
        let hidden = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        if exists(hidden) { throw BackupError.inCloud }
        guard exists(url) else { return nil }
        guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true else { throw BackupError.damaged }
        guard (v.fileSize ?? 0) <= maxTextBytes else { throw BackupError.tooBig }
        guard let data = try? Data(contentsOf: url) else { throw BackupError.damaged }
        return data
    }

    /// A chosen backup, still locked.
    static func locked(_ url: URL) throws -> Data {
        guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true else { throw BackupError.notABackup }
        guard (v.fileSize ?? 0) <= maxBytes else { throw BackupError.tooBig }
        guard let data = try? Data(contentsOf: url) else { throw BackupError.cannotOpen }
        return data
    }

    /// From the old Alfred: its folder in Files, or memory.json, history.json or Jarvis Notes.md from it. Its settings, helper
    /// shortcuts and log were never in that folder. `service`: older text has no mark of who wrote it, and gets this one, as
    /// it does when Alfred is updated.
    static func old(_ url: URL, service: Provider) throws -> BackupContents { try old(joining: [oldPart(url, service: service)]) }

    /// Files chosen together are one restore, so that one "Put back" undoes all of it.
    static func old(joining parts: [BackupContents]) throws -> BackupContents {
        var c = BackupContents()
        func take<T>(_ path: WritableKeyPath<BackupContents, T?>, from p: BackupContents) throws {
            guard let v = p[keyPath: path] else { return }
            guard c[keyPath: path] == nil else { throw BackupError.damaged }   // two of the same file: which one is meant?
            c[keyPath: path] = v
        }
        for p in parts {
            try take(\.facts, from: p); try take(\.diary, from: p); try take(\.turns, from: p)
            try take(\.notes, from: p); try take(\.reports, from: p); try take(\.agents, from: p)
            if let n = p.skipped { c.skipped = (c.skipped ?? 0) + n }
        }
        // Nothing in it: "Replace" with that would only take things away.
        guard c.counts.contains(where: { $0.1 > 0 }) else { throw BackupError.notOld }
        try check(c)
        return c
    }

    /// What one chosen folder or file holds.
    static func oldPart(_ url: URL, service: Provider) throws -> BackupContents {
        guard url.resolvingSymlinksInPath().path != Files.root.resolvingSymlinksInPath().path else { throw BackupError.ownFolder }
        var c = BackupContents()
        let folder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        func part(_ p: Part) throws -> Data? {
            folder ? try data(url.appendingPathComponent(p.rawValue)) : url.lastPathComponent == p.rawValue ? try data(url) : nil
        }
        if let d = try part(.memory) {
            guard let m = try? decoder.decode(MemoryFile.self, from: d) else { throw BackupError.damaged }
            c.facts = m.facts
            c.diary = m.diary.map { var x = $0; x.service = x.service ?? service.rawValue; return x }
        }
        if let d = try part(.history) {
            guard let t = try? decoder.decode([Turn].self, from: d) else { throw BackupError.damaged }
            c.turns = t.map { var x = $0; x.service = x.service ?? service.rawValue; return x }
        }
        if let d = try part(.notes) {
            guard let t = String(data: d, encoding: .utf8) else { throw BackupError.damaged }
            c.notes = t
        }
        if folder {
            for p in [Part.reports, .agents] where exists(url.appendingPathComponent(p.rawValue)) {
                let (files, skipped) = try markdown(in: url.appendingPathComponent(p.rawValue))
                if !files.isEmpty { if p == .reports { c.reports = files } else { c.agents = files } }
                c.skipped = (c.skipped ?? 0) + skipped
            }
        }
        return c
    }

    // MARK: - What is here now

    /// `home`: whether the owner ticked it.
    @MainActor static func here(home: Bool = false) async throws -> BackupContents {
        let mem = MemoryStore.shared, s = Settings.shared
        var c = BackupContents()
        (c.facts, c.diary, c.turns, c.settings) = (mem.facts, mem.diary, mem.turns, BackupSettings(s))
        if home { c.home = BackupHome(city: s.homeCity, lat: s.hasHomeLocation ? s.homeLat : nil, lon: s.hasHomeLocation ? s.homeLon : nil) }
        c.log = await ActionLogStore.shared.withoutSpending()
        let start = c
        return try await Task.detached {
            var c = start
            let notes = try data(Files.root.appendingPathComponent(Part.notes.rawValue)).map { String(data: $0, encoding: .utf8) }
            let reports = try markdown(in: Files.dir(Part.reports.rawValue)), agents = try markdown(in: Files.dir(Part.agents.rawValue))
            (c.notes, c.reports, c.agents) = (notes ?? nil, reports.files, agents.files)
            c.skipped = reports.skipped + agents.skipped + (notes == .some(.none) ? 1 : 0)
            return c
        }.value
    }

    /// Keys saved on this iPhone, only to take them out of what goes into a backup.
    static func savedKeys() -> [String] {
        Set(Provider.allCases.map { "key." + $0.rawValue } + CloudProvider.allCases.map(\.keyAccount)).map { Keychain.get($0) }
    }

    /// The finished file. `keys` pasted into a chat, a memory or a note are cut out of it.
    @MainActor static func make(password: String, home: Bool, keys: [String] = savedKeys()) async throws -> (file: Data, contents: BackupContents) {
        var c = try await here(home: home)
        let secrets = keys.filter { $0.count >= minSecretLength }
        if !secrets.isEmpty {
            c.rewrite { text in secrets.reduce(text) { $0.replacingOccurrences(of: $1, with: "(key removed)") } }
        }
        let ready = c
        return (try await Task.detached { try seal(ready, password: password) }.value, ready)
    }

    // MARK: - Adding to what is here

    /// `c` without what is already here. What is here always stays, and what doesn't fit is counted.
    static func additions(_ c: BackupContents, to here: BackupContents) -> (new: BackupContents, left: Int) {
        var new = c, left = 0
        func second(_ d: Date) -> Int { Int(d.timeIntervalSince1970.rounded(.down)) }   // files keep whole seconds
        func plain(_ s: String) -> String { same(s.trimmingCharacters(in: .whitespacesAndNewlines)) }

        if let facts = c.facts, let mine = here.facts {
            var ids = Set(mine.map(\.id)), texts = Set(mine.map { plain($0.text) })
            let fresh = facts.filter { !ids.contains($0.id) && !texts.contains(plain($0.text)) && ids.insert($0.id).inserted && texts.insert(plain($0.text)).inserted }
            let kept = fresh.sorted { $0.date < $1.date }.suffix(max(0, MemoryStore.maxFacts - mine.count))
            left += fresh.count - kept.count
            new.facts = Array(kept)
        }
        if let diary = c.diary, let mine = here.diary {
            var ids = Set(mine.map(\.id)), texts = Set(mine.map { $0.period + "\n" + $0.text })
            let fresh = diary.filter { !ids.contains($0.id) && !texts.contains($0.period + "\n" + $0.text) && ids.insert($0.id).inserted && texts.insert($0.period + "\n" + $0.text).inserted }
            let kept = fresh.suffix(max(0, MemoryStore.maxDiary - mine.count))
            left += fresh.count - kept.count
            new.diary = Array(kept)
        }
        if let turns = c.turns, let mine = here.turns {
            func id(_ t: Turn) -> [String] { [t.u, t.a, "\(second(t.date))"] }
            var seen = Set(mine.map(id))
            // An exchange in both shows it is one history: what is older than the oldest here has been summed up since.
            let summed = here.diary?.isEmpty == false && turns.contains { seen.contains(id($0)) }
            let oldest = summed ? mine.map { second($0.date) }.min() ?? 0 : Int.min
            new.turns = turns.filter { second($0.date) >= oldest && seen.insert(id($0)).inserted }
        }
        if let notes = c.notes, let mine = here.notes, !mine.isEmpty {
            // A line is skipped only as often as it is here already: what repeats in the file stays, and blank lines do.
            var have = mine.split(separator: "\n").reduce(into: [Substring: Int]()) { $0[$1, default: 0] += 1 }
            let rest = notes.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
                guard let n = have[line], n > 0 else { return true }
                have[line] = n - 1
                return false
            }
            new.notes = rest.allSatisfy(\.isEmpty) ? nil : rest.joined(separator: "\n").trimmingCharacters(in: .newlines)
        }
        if let reports = c.reports {
            var mine = Dictionary((here.reports ?? []).map { (same($0.name), $0.text) }) { a, _ in a }
            new.reports = reports.compactMap { r in
                // Another report with the same name gets a number; the same report is already here, whatever its number.
                let stem = String(r.name.dropLast(3))
                var name = r.name, n = 1
                while let there = mine[same(name)] {
                    if there == r.text { return nil }
                    n += 1; name = "\(stem) (\(n)).md"
                }
                mine[same(name)] = r.text
                return BackupFile(name: name, text: r.text)
            }
        }
        if let agents = c.agents {
            // An agent is called by its name, so there must not be a second one with other tools. An untouched example gives way.
            func called(_ f: BackupFile) -> String { same(CustomAgents.parse(f.text, fallback: String(f.name.dropLast(3))).name) }
            let mine = (here.agents ?? []).filter { f in
                !(CustomAgents.examples.contains { $0.file == f.name && $0.text == f.text } && agents.contains { same($0.name) == same(f.name) && $0 != f })
            }
            var files = Set(mine.map { same($0.name) }), names = Set(mine.map(called))
            let gone = (here.agents ?? []).filter { !mine.contains($0) }
            new.agents = agents.compactMap { f in
                guard !files.contains(same(f.name)), !names.contains(called(f)) else {
                    if !mine.contains(f) { left += 1 }
                    return nil
                }
                files.insert(same(f.name)); names.insert(called(f))
                // Under the example's own file name, or "planner.md" would end up beside "Planner.md".
                return BackupFile(name: gone.first { same($0.name) == same(f.name) }?.name ?? f.name, text: f.text)
            }
        }
        if let s = c.settings, var mine = here.settings {   // only the helper shortcuts are something to add
            var names = Set(mine.helpers.map { same($0.name) })
            mine.helpers += s.helpers.filter { names.insert(same($0.name)).inserted }.map { Helper(name: $0.name, about: $0.about) }
            new.settings = mine == here.settings ? nil : mine
        }
        if new.facts?.isEmpty != false, new.diary?.isEmpty != false { (new.facts, new.diary) = (nil, nil) }
        if new.turns?.isEmpty == true { new.turns = nil }
        if new.notes?.isEmpty == true { new.notes = nil }
        if new.reports?.isEmpty == true { new.reports = nil }
        if new.agents?.isEmpty == true { new.agents = nil }
        if let h = here.home, !h.city.isEmpty || c.home?.city.isEmpty != false, h.lat != nil || c.home?.lat == nil { new.home = nil }
        return (new, left)
    }

    // MARK: - Putting it in place

    /// What Alfred keeps in Files.
    enum Part: String, CaseIterable, Codable { case memory = "memory.json", history = "history.json", notes = "Jarvis Notes.md", reports = "Reports", agents = "Agents" }

    /// How to go back. It is written before the first change, so a restore that was cut off is undone at the next start.
    private struct Earlier: Codable {
        var date = Date()
        var finished = false
        /// What is changed, and which of it was there before.
        var parts: [Part], had: [Part]
        var settings: BackupSettings?
        var city: String?
        /// Nil: home was not touched. The point itself waits in the Keychain, like home.
        var hadHome: Bool?
        var log: [UUID] = []
    }
    private static let homeBefore = "home.before"

    static var work: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("alfred-restore", isDirectory: true) }
    private static var next: URL { work.appendingPathComponent("next", isDirectory: true) }
    private static var before: URL { work.appendingPathComponent("before", isDirectory: true) }
    private static var older: URL { work.appendingPathComponent("older", isDirectory: true) }

    private static func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }
    private static func remove(_ u: URL) throws { if exists(u) { try FileManager.default.removeItem(at: u) } }
    private static func earlier() -> Earlier? {
        (try? Data(contentsOf: before.appendingPathComponent("earlier.json"))).flatMap { try? decoder.decode(Earlier.self, from: $0) }
    }
    private static func note(_ e: Earlier) throws {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try Protect.write(encoder.encode(e), to: before.appendingPathComponent("earlier.json"))
    }
    /// When the state that can be put back was set aside; nil when there is none.
    static var earlierDate: Date? { earlier().flatMap { $0.finished ? $0.date : nil } }

    /// Changes whenever a file of Alfred's does.
    private static func stamp() -> [String] {
        func one(_ u: URL) -> String {
            let a = try? FileManager.default.attributesOfItem(atPath: u.path)
            return "\(u.lastPathComponent) \((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) \(a?[.size] ?? 0)"
        }
        return Part.allCases.flatMap { p -> [String] in
            let u = Files.root.appendingPathComponent(p.rawValue)
            let inside = (p == .reports || p == .agents) ? (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? [] : []
            return [one(u)] + inside.map(one).sorted()
        }
    }

    static func protect(_ url: URL, _ kind: FileProtectionType) throws {
        #if !targetEnvironment(macCatalyst)   // the Mac the tests run on refuses it
        try FileManager.default.setAttributes([.protectionKey: kind], ofItemAtPath: url.path)
        #endif
    }
    /// A file, or a folder with everything in it.
    private static func all(_ u: URL) -> [URL] { [u] + (FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []) }

    /// Writes the new files beside the present ones; nothing of Alfred's is touched yet. They are unreadable while the iPhone
    /// is locked, until they are moved into place.
    private static func stage(_ c: BackupContents, here: BackupContents, replace: Bool,
                              protect: (URL, FileProtectionType) throws -> Void) throws -> [Part] {
        let fm = FileManager.default
        try remove(next)
        try fm.createDirectory(at: next, withIntermediateDirectories: true)
        try protect(next, .complete)
        var parts: [Part] = []
        func put(_ p: Part, _ data: Data) throws { try data.write(to: next.appendingPathComponent(p.rawValue), options: .atomic); parts.append(p) }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.prettyPrinted]
        if let facts = c.facts, let diary = c.diary {
            // Newest last, as Alfred reads them. Added summaries are of older chats.
            try put(.memory, encoder.encode(replace ? MemoryFile(facts: facts, diary: diary)
                : MemoryFile(facts: ((here.facts ?? []) + facts).sorted { $0.date < $1.date }, diary: diary + (here.diary ?? []))))
        }
        if let turns = c.turns { try put(.history, encoder.encode(replace ? turns : ((here.turns ?? []) + turns).sorted { $0.date < $1.date })) }
        if let notes = c.notes {
            let mine = replace ? "" : here.notes ?? ""
            try put(.notes, Data((mine.isEmpty ? notes : mine + (mine.hasSuffix("\n") ? "" : "\n") + notes + "\n").utf8))
        }
        for (p, files) in [(Part.reports, c.reports), (.agents, c.agents)] {
            guard let files else { continue }
            let folder = next.appendingPathComponent(p.rawValue, isDirectory: true)
            // A copy, so that anything else the owner keeps in there stays.
            try fm.copyItem(at: Files.dir(p.rawValue), to: folder)
            if replace {
                for u in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where u.pathExtension.lowercased() == "md" { try fm.removeItem(at: u) }
            }
            for f in files { try Data(f.text.utf8).write(to: folder.appendingPathComponent(f.name), options: .atomic) }
            parts.append(p)
        }
        for u in all(next) { try protect(u, .complete) }   // copies keep the class they had
        return parts
    }

    /// Puts a checked file in place, all of it or nothing. Returns how many things didn't fit or were already here in another form.
    /// `move`, `saveHome` and `protect` are given only by tests.
    @MainActor static func restore(_ c: BackupContents, replace: Bool,
                                   move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) },
                                   saveHome: @escaping (Double, Double) -> Bool = Settings.saveHome,
                                   protect: @escaping @Sendable (URL, FileProtectionType) throws -> Void = { try Backup.protect($0, $1) }) async throws -> Int {
        try check(c)
        for p in [Part.reports, .agents] { _ = Files.dir(p.rawValue) }
        let stamped = stamp(), here = try await here(home: true)
        var (new, left) = replace ? (c, 0) : additions(c, to: withEveryName(here))
        // Notes that are here but can't be read as text stay as they are.
        if !replace, new.notes != nil, here.notes == nil, exists(Files.root.appendingPathComponent(Part.notes.rawValue)) { (new.notes, left) = (nil, left + 1) }
        let ready = new, parts: [Part]
        do { parts = try await Task.detached { try stage(ready, here: here, replace: replace, protect: protect) }.value } catch { try? remove(next); throw BackupError.notSaved }
        // The log only ever gains lines: what Alfred did or spent on this iPhone stays in it.
        guard let logged = await ActionLogStore.shared.add(c.log ?? []) else { try? remove(next); throw BackupError.notSaved }
        // Nothing new: what can be put back stays the state from before the first time.
        if !replace, parts.isEmpty, new.settings == nil, new.home == nil { try? remove(next); return left }
        do {
            guard stamp() == stamped else { throw BackupError.changed }
            try swap(new, parts: parts, replace: replace, logged: logged, move: move, saveHome: saveHome, protect: protect)
        } catch {
            await ActionLogStore.shared.remove(logged)
            throw error as? BackupError ?? .notSaved
        }
        return left
    }

    /// For adding: a file that couldn't be read still has its name, and nothing may be written over it.
    private static func withEveryName(_ here: BackupContents) -> BackupContents {
        var c = here
        for (p, list) in [(Part.reports, \BackupContents.reports), (.agents, \BackupContents.agents)] {
            let read = c[keyPath: list] ?? []
            let names = (try? FileManager.default.contentsOfDirectory(atPath: Files.dir(p.rawValue).path)) ?? []
            c[keyPath: list] = read + names.filter { n in !read.contains { $0.name == n } }.map { BackupFile(name: $0, text: "") }
        }
        return c
    }

    /// On the main thread in one go, so that nothing of Alfred's is written in between.
    @MainActor private static func swap(_ c: BackupContents, parts: [Part], replace: Bool, logged: [UUID],
                                        move: (URL, URL) throws -> Void, saveHome: @escaping (Double, Double) -> Bool,
                                        protect: (URL, FileProtectionType) throws -> Void) throws {
        let s = Settings.shared, fm = FileManager.default
        defer { try? remove(next) }
        let point = c.home.flatMap { h in h.lat.flatMap { lat in h.lon.map { (lat, $0) } } }.flatMap { replace || !s.hasHomeLocation ? $0 : nil }
        let city = c.home.flatMap { !$0.city.isEmpty && (replace || s.homeCity.isEmpty) ? $0.city : nil }
        try remove(older)
        if exists(before) { try fm.moveItem(at: before, to: older) }
        let homeKept = Keychain.get(homeBefore)
        do {
            try fm.createDirectory(at: before, withIntermediateDirectories: true)
            let had = parts.filter { exists(Files.root.appendingPathComponent($0.rawValue)) }
            var e = Earlier(parts: parts, had: had, settings: c.settings == nil ? nil : BackupSettings(s), city: city == nil ? nil : s.homeCity,
                            hadHome: point == nil ? nil : s.hasHomeLocation, log: logged)
            if e.hadHome == true, !saveEarlierHome("\(s.homeLat),\(s.homeLon)") { throw BackupError.notSaved }
            try note(e)
            for p in parts {
                let mine = Files.root.appendingPathComponent(p.rawValue)
                if exists(mine) { try move(mine, before.appendingPathComponent(p.rawValue)) }
                // Back to the class each of these has in Files.
                for u in all(next.appendingPathComponent(p.rawValue)) { try protect(u, Protect.kind(mine)) }
                try move(next.appendingPathComponent(p.rawValue), mine)
            }
            c.settings?.apply(to: s)
            if let city { s.homeCity = city }
            if let point {
                _ = ArrivalBriefManager.shared.keepHome(point.0, point.1, save: saveHome)
                guard s.hasHomeLocation, s.homeLat == point.0, s.homeLon == point.1 else { throw BackupError.notSaved }
            }
            e.finished = true
            try note(e)
        } catch {
            if let e = earlier() { do { try goBack(e) } catch { throw BackupError.halfway } }
            try? remove(before)
            if exists(older) { try? fm.moveItem(at: older, to: before) }
            _ = saveEarlierHome(homeKept)
            MemoryStore.shared.reload()
            throw error
        }
        try? remove(older)
        if point == nil { _ = saveEarlierHome("") }
        MemoryStore.shared.reload()
        UndoStack.shared.forgetMemories()
    }

    private static func saveEarlierHome(_ s: String) -> Bool { Keychain.set(homeBefore, s, accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly) }

    /// Can be cut off and started again at any point. The caller removes `before`.
    @MainActor private static func goBack(_ e: Earlier) throws {
        let s = Settings.shared
        for p in e.parts {
            let mine = Files.root.appendingPathComponent(p.rawValue), kept = before.appendingPathComponent(p.rawValue)
            // Not set aside: either it was never reached, or there was none and what is there came with the file.
            guard exists(kept) else {
                if !e.had.contains(p) { try remove(mine) }
                continue
            }
            try remove(mine)
            try FileManager.default.moveItem(at: kept, to: mine)
        }
        e.settings?.apply(to: s)
        if let city = e.city { s.homeCity = city }
        if let had = e.hadHome {
            let p = Keychain.get(homeBefore).split(separator: ",").compactMap { Double($0) }
            if had, p.count == 2 { _ = ArrivalBriefManager.shared.keepHome(p[0], p[1]) } else if !had {
                s.hasHomeLocation = false
                Keychain.set("home", "")
                if s.arrivalBriefOn { ArrivalBriefManager.shared.setToggle(false) }   // it can't watch a home that isn't there
            }
        }
    }

    /// "Put back what was here before". Once: the earlier state is then the present one.
    @MainActor static func putBack() async throws {
        guard var e = earlier(), e.finished else { throw BackupError.nothingEarlier }
        do { e.finished = false; try note(e) } catch { throw BackupError.notSaved }
        do { try goBack(e) } catch { throw BackupError.halfway }
        forgetEarlier()
        MemoryStore.shared.reload()
        UndoStack.shared.forgetMemories()
        await ActionLogStore.shared.remove(e.log)
    }

    static func forgetEarlier() { try? remove(before); _ = saveEarlierHome("") }

    /// At launch, before anything reads the files: a restore or a step back that was cut off is taken back.
    @MainActor static func finishInterrupted() {
        guard exists(work) else { return }
        // Unreadable, not absent: the iPhone has not been unlocked yet. The next start sees to it.
        if exists(before.appendingPathComponent("earlier.json")), earlier() == nil { return }
        if let e = earlier(), !e.finished {
            guard (try? goBack(e)) != nil else { return }   // tried again at the next start
            try? remove(before)
            Task { await ActionLogStore.shared.remove(e.log) }
        }
        if exists(older) {
            if earlier() == nil { try? remove(before); try? FileManager.default.moveItem(at: older, to: before) } else { try? remove(older) }
        } else if earlier() == nil { try? remove(before) }
        try? remove(next)
    }
}
