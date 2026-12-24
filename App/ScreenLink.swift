import Foundation

// What the app and the Alfred Screen extension both need to know about sharing the screen. Compiled into both
// targets; Foundation only, so it is tested on its own.

/// The install's own provisioning profile.
enum InstallProfile {
    static func plist(_ data: Data) -> [String: Any]? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound),
                                                           options: [], format: nil) as? [String: Any]
    }

    /// The app groups this profile really grants.
    static func groups(_ data: Data) -> [String] {
        let rights = plist(data)?["Entitlements"] as? [String: Any]
        return rights?["com.apple.security.application-groups"] as? [String] ?? []
    }
}

/// What the extension last wrote down about a share. Only the extension writes it.
struct ShareStatus: Codable, Equatable {
    var started: Date
    /// The extension was running then.
    var alive: Date
    /// iOS last sent a new picture; a still screen sends none.
    var changed: Date?
    /// screen.jpg was last saved, or saved again because the screen is still.
    var saved: Date?
    /// The newest picture that was not of Alfred himself.
    var other: Date?
    /// When before.jpg and earlier.jpg were taken; nil when there are none.
    var before: Date?
    var earlier: Date?
    var ended: Date?

    init(started: Date) { self.started = started; alive = started }
}

enum ShareState: Equatable {
    case noExtension, noFolder, never, starting, noPicture, ended, lost
    /// The phone is recording or mirroring the screen, but not into Alfred's folder.
    case unseen
    /// `still`: how long iOS has reported no change on the screen.
    case live(still: TimeInterval)

    /// A share silent for longer than this is not live. The pilot's limit for a picture is the same.
    static let limit: TimeInterval = 6

    /// `captured`: the phone says its screen is being recorded or mirrored, by whatever app.
    static func of(_ s: ShareStatus?, now: Date, captured: Bool) -> ShareState {
        guard let s else { return captured ? .unseen : .never }
        if s.ended != nil { return captured ? .unseen : .ended }
        // A date in the future (the clock was set back) is not fresh either.
        func fresh(_ d: Date) -> Bool { abs(now.timeIntervalSince(d)) <= limit }
        guard fresh(s.alive) else { return captured ? .unseen : .lost }
        if let saved = s.saved, fresh(saved) { return .live(still: max(0, now.timeIntervalSince(s.changed ?? saved))) }
        return now.timeIntervalSince(s.started) < 10 ? .starting : .noPicture
    }

    var isLive: Bool { if case .live = self { return true }; return false }
    /// The owner has tapped Start Broadcast, whether or not a picture has come yet.
    var isRunning: Bool { isLive || self == .starting || self == .noPicture }
    /// Sharing cannot work on this install, whatever the owner taps.
    var isImpossible: Bool { self == .noExtension || self == .noFolder }

    /// What to say and do, for the answer, the screen and the system check alike.
    var line: String {
        let how = "Tap Screen in Alfred, choose Alfred Screen, then Start Broadcast, called Start Sharing on iOS 27."
        let instead = "Until then, take a screenshot and ask me about it."
        switch self {
        case .noExtension: return "I can't watch your screen, master: this install left out Alfred Screen. Install me again from SideStore, the same way as last time, and keep the app extensions. \(instead)"
        case .noFolder: return "I can't watch your screen, master: this install has no shared folder for Alfred Screen to leave its pictures in. Install me again from SideStore, the same way as last time. \(instead)"
        case .never: return "Your screen isn't being shared, master. \(how) If the red mark goes out at once, iPhone won't run Alfred Screen on this install; take a screenshot and ask me about it."
        case .starting: return "Screen sharing is just starting, master. Give it a moment."
        case .noPicture: return "Sharing is on, master, but iPhone is sending me no picture. A phone call can cause that. Stop sharing, then start it again."
        case .ended: return "Screen sharing is off, master. \(how)"
        case .lost: return "Screen sharing stopped by itself, master. \(how)"
        case .unseen: return "Your iPhone is recording or mirroring the screen, master, but no picture reaches me. \(how)"
        case .live: return "I can see your screen, master."
        }
    }
    static let onlyAlfred = "Sharing is on, master, but so far I've only seen myself. Go to the app you mean and say my name and “look at my screen”, or come back here afterwards."
    static let oldPicture = "The last picture of your screen is more than ten minutes old, master, so I won't use it. Go to the app and say my name there."

    /// A picture from before Alfred was opened is never used when older than this.
    static let beforeLimit: TimeInterval = 600
    /// What to do about that picture.
    enum Before: Equatable {
        case use, tooOld, onlyAlfred
        /// Why there is none, when it is not used.
        var why: String { self == .tooOld ? ShareState.oldPicture : ShareState.onlyAlfred }
    }
    /// `age` is nil when there is no picture; `maxAge` can only make the limit shorter.
    static func before(age: TimeInterval?, maxAge: TimeInterval?) -> Before {
        guard let age else { return .onlyAlfred }
        return age <= min(maxAge ?? beforeLimit, beforeLimit) ? .use : .tooOld
    }

    /// "12 seconds" or "4 minutes".
    static func age(_ t: TimeInterval) -> String {
        let s = max(1, Int(t.rounded())), n = s < 90 ? s : Int((t / 60).rounded())
        return "\(n) \(s < 90 ? "second" : "minute")\(n == 1 ? "" : "s")"
    }
}

/// The folder both sides share, and the files in it.
struct ShareFolder {
    let url: URL

    static let base = "group.com.myjarvis.app"

    enum File: String {
        case screen = "screen.jpg"     // what is on the screen now
        case before = "before.jpg"     // the last picture before Alfred came to the front
        case earlier = "earlier.jpg"   // one from some seconds before that
        case status = "share.json"     // ShareStatus; written by the extension
        case front = "alfred-in-front" // since when; kept fresh by the app while it is in front
        case stop = "stop-sharing"     // written by the app; the extension ends the share
    }

    /// The group names to try, best first. Both sides must come to the same one, so a group that the app's and the
    /// extension's profiles both grant wins; the usual names are only guesses for an install without a profile.
    static func names(app: [String], ext: [String], alt: [String], bundleID: String) -> [String] {
        let both = app.filter(ext.contains)
        let granted = both.filter { $0.hasPrefix(base) } + (app + ext).filter { $0.hasPrefix(base) } + both
        let guesses = bundleID.split(separator: ".")
            .filter { $0.count == 10 && $0.allSatisfy { $0.isUppercase || $0.isNumber } }.map { "\(base).\($0)" }
        var seen = Set<String>()
        return (granted + alt + guesses + [base] + app + ext).filter { seen.insert($0).inserted }
    }

    /// The folder of this install, or nil when it has none. Works from the app and from the extension inside it.
    static func find(_ bundle: Bundle = .main) -> ShareFolder? {
        let inside = bundle.bundleURL.pathExtension == "appex"
        let app = inside ? bundle.bundleURL.deletingLastPathComponent().deletingLastPathComponent() : bundle.bundleURL
        let ext = inside ? bundle.bundleURL : broadcastExtension(in: app)
        func granted(_ place: URL?) -> [String] {
            place.flatMap { try? Data(contentsOf: $0.appendingPathComponent("embedded.mobileprovision")) }.map(InstallProfile.groups) ?? []
        }
        let all = names(app: granted(app), ext: granted(ext),
                        alt: bundle.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? [],
                        bundleID: bundle.bundleIdentifier ?? "")
        for name in all {
            if let u = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: name) { return ShareFolder(url: u) }
        }
        return nil
    }

    static func broadcastExtension(in app: URL) -> URL? {
        let items = try? FileManager.default.contentsOfDirectory(at: app.appendingPathComponent("PlugIns"), includingPropertiesForKeys: nil)
        return items?.first { $0.pathExtension == "appex" && (Bundle(url: $0)?.bundleIdentifier ?? "").lowercased().contains("broadcast") }
    }

    func place(_ f: File) -> URL { url.appendingPathComponent(f.rawValue) }
    func read(_ f: File) -> Data? { try? Data(contentsOf: place(f)) }
    /// Pictures can't be read while the iPhone is locked; both sides need the other files then.
    @discardableResult func write(_ data: Data, _ f: File) -> Bool {
        let picture = [.screen, .before, .earlier].contains(f)
        return (try? data.write(to: place(f), options: picture ? [.atomic, .completeFileProtectionUnlessOpen] : .atomic)) != nil
    }
    func remove(_ files: File...) { for f in files { try? FileManager.default.removeItem(at: place(f)) } }
    func removePictures() { remove(.screen, .before, .earlier) }

    var status: ShareStatus? { read(.status).flatMap { try? JSONDecoder().decode(ShareStatus.self, from: $0) } }
    func write(_ s: ShareStatus) { if let d = try? JSONEncoder().encode(s) { write(d, .status) } }

    var stopAsked: Bool { FileManager.default.fileExists(atPath: place(.stop).path) }

    /// The app calls this every second while it is in front.
    func markFront(since: Date) { write(Data(String(since.timeIntervalSince1970).utf8), .front) }
    /// Since when Alfred is in front, or nil. A mark that is no longer kept fresh is from an app that died there.
    func front(now: Date) -> Date? {
        guard let t = read(.front).flatMap({ Double(String(decoding: $0, as: UTF8.self)) }),
              let kept = try? FileManager.default.attributesOfItem(atPath: place(.front).path)[.modificationDate] as? Date,
              abs(now.timeIntervalSince(kept)) < 4 else { return nil }
        return Date(timeIntervalSince1970: t)
    }
}

/// The last dozen pictures, one a second and in memory only, so that the ones from before Alfred came to the front
/// can still be found when he is there.
struct RecentPictures {
    typealias Item = (at: Date, jpeg: Data)
    private var items: [Item] = []

    mutating func add(_ jpeg: Data, at: Date) {
        items.append((at, jpeg))
        if items.count > 12 { items.removeFirst() }
    }
    mutating func clear() { items = [] }

    /// Alfred came to the front at `since`. Forgets the pictures of him opening, and gives the last one before that and,
    /// if it differs, one from at least 8 s before: the way to Alfred often leads over the Home Screen.
    mutating func before(_ since: Date) -> (last: Item, earlier: Item?)? {
        items.removeAll { $0.at > since.addingTimeInterval(-1) }
        guard let last = items.last else { return nil }
        return (last, items.last { $0.at <= since.addingTimeInterval(-8) && $0.jpeg != last.jpeg })
    }
}
