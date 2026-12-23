import Foundation

/// The protection class of every private file. `complete`: unreadable while the iPhone is locked.
enum Protect {
    static func kind(_ url: URL) -> FileProtectionType {
        let name = url.lastPathComponent, folder = url.deletingLastPathComponent().lastPathComponent
        // Fixed spoken lines only, and they are played on a locked iPhone.
        if name == "lines" || folder == "lines" { return .completeUntilFirstUserAuthentication }
        // Written on a locked iPhone too (an exchange asked by name, a question kept, research that ends late):
        // unless-open lets a new file be made then, and still nothing closed can be read.
        if ["memory.json", "history.json", "kept.json", "Reports"].contains(name) || folder == "Reports" || name.contains(".damaged.") {
            return .completeUnlessOpen
        }
        return .complete
    }

    static func options(_ kind: FileProtectionType) -> Data.WritingOptions {
        switch kind {
        case .completeUnlessOpen: return [.atomic, .completeFileProtectionUnlessOpen]
        case .completeUntilFirstUserAuthentication: return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        default: return [.atomic, .completeFileProtection]
        }
    }

    /// Replaced only by tests. A Mac with a locked screen refuses protected files, so there the class is left off.
    static var writer: (Data, URL, Data.WritingOptions) throws -> Void = { data, url, options in
        #if targetEnvironment(macCatalyst)
        try data.write(to: url, options: .atomic)
        #else
        try data.write(to: url, options: options)
        #endif
    }
    static func write(_ data: Data, to url: URL) throws { try writer(data, url, options(kind(url))) }

    /// Files from older versions get their class. At each start: one that can't be changed now is tried again.
    static func apply(set: (URL, FileProtectionType) throws -> Void = { try Backup.protect($0, $1) }) {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var all = ["memory.json", "history.json", "kept.json", "Jarvis Notes.md", "Reports", "Agents"].map { Files.root.appendingPathComponent($0) }
        all += [Backup.work.appendingPathComponent("before/earlier.json")]
        let log = support.appendingPathComponent("ultron")
        all += ((try? fm.contentsOfDirectory(at: log, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix("action-log") }
        all.append(fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("lines"))
        for u in all where fm.fileExists(atPath: u.path) {
            let inside = (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []
            for f in [u] + inside { try? set(f, kind(f)) }
        }
    }
}
