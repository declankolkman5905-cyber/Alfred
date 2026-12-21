import Foundation

/// Where the turn that queued a phone action got its information from.
enum ActionOrigin: Equatable, Sendable {
    /// No outside content reached the model during the turn: only the owner's own words.
    case ownerOnly
    /// At least one untrusted tool result (a web page, a calendar invite, a contact note, the
    /// clipboard) reached the model during the turn, so the action may be one an attacker asked for.
    case outsideContent
}

/// The pure rules for holding a phone action until the owner confirms: whether an action needs
/// confirmation and what the prompt says. No UI or authentication here, so these are tested on
/// their own; the app layer asks the owner.
enum ActionGate {
    /// The longest part of the action's label shown in the prompt.
    static let labelLimit = 120

    /// What Alfred says when the owner declines, or authentication is unavailable or fails.
    static let declined = "Very good. I've left that for you to do yourself."

    /// Whether an already user-approved action needs device-owner authentication as a second check.
    /// Every queued action still requires a native on-screen approval. Outside or unmarked origins
    /// additionally require Face ID or the device passcode; this fails closed after a restart.
    static func needsOwner(_ origin: ActionOrigin?) -> Bool {
        switch origin {
        case .ownerOnly?: return false
        case .outsideContent?, nil: return true
        }
    }

    /// The origin of every action from a turn; an image (a screen frame or a photo) counts as
    /// outside content because it can show text someone else wrote.
    static func origin(sawOutsideContent: Bool, sawImage: Bool = false) -> ActionOrigin {
        sawOutsideContent || sawImage ? .outsideContent : .ownerOnly
    }

    /// How the prompt names a link the model asked to open: the site for a web link, otherwise
    /// the app its scheme opens.
    static func linkLabel(_ link: String) -> String {
        guard let u = URL(string: link), let scheme = u.scheme else {
            return "the link opens"
        }
        let lowerScheme = scheme.lowercased()
        if lowerScheme == "http" || lowerScheme == "https" {
            if let host = u.host, !host.isEmpty {
                return "the link to \(host) opens"
            }
            return "the link opens"
        }
        return "the \(lowerScheme) link opens"
    }

    /// The prompt: says outside content came first, then names the action on one line. The label
    /// is cut at its first "; " (dropping notes such as "the user taps Send") and capped at
    /// `labelLimit` characters.
    static func reason(assistant: String, label: String) -> String {
        let head = label.range(of: "; ").map { String(label[..<$0.lowerBound]) } ?? label
        let oneLine = head.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        let named = oneLine.isEmpty ? "a phone action" : oneLine
        let capital = named.prefix(1).uppercased() + named.dropFirst()
        let short = capital.count > labelLimit ? String(capital.prefix(labelLimit - 1)) + "…" : capital
        let end = short.hasSuffix(".") || short.hasSuffix("…") ? "" : "."
        return "\(assistant) used saved or external context. Confirm: \(short)\(end)"
    }
}
