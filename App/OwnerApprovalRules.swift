import Foundation

/// The pure rules behind owner approval: which links can be approved, what the Face ID prompt
/// says, and which Keychain access group counts as the app's own. No Keychain, UI or kernel here,
/// so these are tested on their own.
enum OwnerApprovalRules {
    /// The longest part of the caller's reason shown in the Face ID prompt.
    static let reasonLimit = 80

    /// What a link turns into when checked for approval.
    enum LinkCheck: Equatable {
        case approvable(host: String, port: UInt16)
        /// Not an https link with a host.
        case unsupported
        /// An https link whose address can't be trusted or used.
        case invalid
    }

    /// How a link the pilot proposes is opened once the owner has allowed it: Face ID in every case.
    enum PilotOpen: Equatable {
        /// UltronHost asks for Face ID, bound to the address.
        case web
        /// The device owner confirms, then iOS shows the composer, its call prompt or the Shortcut.
        case ownerCheck(reason: String)
        case refused
    }
    static func pilotOpen(_ url: URL) -> PilotOpen {
        switch url.scheme?.lowercased() {
        case "https": return .web
        case "mailto": return .ownerCheck(reason: "Allow Alfred to prepare an email")
        case "sms": return .ownerCheck(reason: "Allow Alfred to prepare a message")
        case "tel", "facetime", "facetime-audio": return .ownerCheck(reason: "Allow Alfred to start a call")
        case "shortcuts": return .ownerCheck(reason: "Allow Alfred to run a Shortcut")
        default: return .refused
        }
    }

    /// Only https links with a host are approvable. A user name or password before the host
    /// (https://bank.com@evil.example) hides the real address, so such links are refused.
    static func check(_ url: URL) -> LinkCheck {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty else {
            return .unsupported
        }
        guard url.user == nil, url.password == nil else { return .invalid }
        let port = url.port ?? 443
        guard (1...65_535).contains(port) else { return .invalid }
        return .approvable(host: host, port: UInt16(port))
    }

    /// The Face ID prompt: the host first, then the caller's reason on one line, cut to
    /// `reasonLimit` characters so a long reason can't push the host out of view.
    static func prompt(host: String, reason: String) -> String {
        let oneLine = reason.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard !oneLine.isEmpty else { return "Open \(host)" }
        let short = oneLine.count > reasonLimit ? String(oneLine.prefix(reasonLimit - 1)) + "…" : oneLine
        return "Open \(host): \(short)"
    }

    /// Whether `group` is the app's own application-identifier group: the 10-character app ID
    /// prefix (A-Z and 0-9), a dot, then exactly this bundle ID. Never an App Group.
    static func isAppIdentifierGroup(_ group: String, bundleID: String) -> Bool {
        guard !bundleID.isEmpty, group.hasSuffix("." + bundleID) else { return false }
        let prefix = group.dropLast(bundleID.count + 1)
        return prefix.count == 10 && prefix.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
    }
}
