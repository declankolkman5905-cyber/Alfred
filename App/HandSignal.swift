import CryptoKit
import Foundation

/// What Alfred and his tapping helper say to each other, on this iPhone only. Compiled into both: the app, and the
/// AlfredHand test runner that a Mac starts, because iOS lets only a test runner touch other apps.
/// Every message is signed with a key made for this start, carries its time, and counts once.
enum HandSignal {
    static let port: UInt16 = 8377
    static let environmentKey = "ALFRED_HAND_KEY"
    /// The longest message, in bytes, and how old one may be.
    static let longest = 16_384
    static let lifetime: TimeInterval = 10

    struct Ask: Codable, Equatable {
        /// hello only shows that the helper runs. look judges the spot. Neither touches anything.
        /// tap touches the spot of the look before it, so that Alfred can still take it back after the slow part.
        enum Kind: String, Codable { case hello, look, tap }
        var kind: Kind
        var id = UUID().uuidString
        var time = Date().timeIntervalSince1970
        /// The apps the owner allows, by bundle identifier.
        var apps: [String] = []
        /// Where, as a part of the screen from 0 to 1.
        var x = 0.0
        var y = 0.0
        /// What Alfred means to tap, in his words.
        var says = ""
        /// For a tap: the id of the look that found nothing against it.
        var look: String?
    }

    /// What the helper found harmless and may tap: this one spot, once, and soon.
    struct Ready {
        static let lifetime: TimeInterval = 2
        let id: String
        let app: String
        let x, y, time: Double

        func allows(_ ask: Ask, now: Double = Date().timeIntervalSince1970) -> Bool {
            ask.kind == .tap && ask.look == id && ask.x == x && ask.y == y && ask.apps.contains(app) && (0...Self.lifetime).contains(now - time)
        }
    }

    struct Answer: Codable, Equatable {
        /// The id of the ask.
        var id: String
        var tapped = false
        /// Why he did not tap. The owner can still do it.
        var refusal: HandRules.Refusal?
    }

    /// The key as it comes from the Mac: 64 hexadecimal digits.
    static func key(_ hex: String?) -> SymmetricKey? {
        guard let hex, hex.utf8.count == 64 else { return nil }
        var bytes = [UInt8]()
        var rest = Substring(hex)
        while !rest.isEmpty {
            let pair = rest.prefix(2)
            guard pair.allSatisfy(\.isHexDigit), let byte = UInt8(pair, radix: 16) else { return nil }
            bytes.append(byte)
            rest = rest.dropFirst(2)
        }
        return SymmetricKey(data: bytes)
    }

    /// `part` keeps an answer from passing as an ask, and ties it to its ask.
    static func seal(_ value: some Encodable, part: String, key: SymmetricKey) throws -> Data {
        let body = try JSONEncoder().encode(value)
        return Data(HMAC<SHA256>.authenticationCode(for: Data((part + "|").utf8) + body, using: key)) + body
    }

    static func open<T: Decodable>(_ type: T.Type, from message: Data, part: String, key: SymmetricKey) -> T? {
        let message = Data(message)
        guard message.count > 32, message.count <= longest else { return nil }
        let body = message.dropFirst(32)
        guard HMAC<SHA256>.isValidAuthenticationCode(message.prefix(32), authenticating: Data((part + "|").utf8) + body, using: key)
        else { return nil }
        return try? JSONDecoder().decode(type, from: body)
    }

    /// Lets each ask through once, and only while it is fresh.
    struct Once {
        private var seen: [String: Double] = [:]
        mutating func admits(_ ask: Ask, now: Double = Date().timeIntervalSince1970) -> Bool {
            seen = seen.filter { now - $0.value <= 2 * lifetime }
            guard abs(now - ask.time) <= lifetime, seen[ask.id] == nil else { return false }
            seen[ask.id] = ask.time
            return true
        }
    }
}

/// The apps Alfred can tap in at all. The owner switches each one on; none is on by itself.
/// No bank, no shop, no messages, no settings and no browser: a web page can be any of those, in any language.
struct HandApp: Identifiable, Equatable {
    let id: String
    let name: String
    /// Draws its own board, so its squares have no names. Only here may he tap a spot without one.
    var drawn = false

    static let all = [
        HandApp(id: "com.chess.iphone", name: "Chess.com", drawn: true),
        HandApp(id: "org.lichess.mobileV2", name: "Lichess", drawn: true),
        HandApp(id: "com.spotify.client", name: "Spotify"),
        HandApp(id: "com.apple.Music", name: "Apple Music"),
        HandApp(id: "com.google.ios.youtube", name: "YouTube"),
        HandApp(id: "com.google.ios.youtubemusic", name: "YouTube Music"),
        HandApp(id: "com.netflix.Netflix", name: "Netflix"),
        HandApp(id: "com.apple.Maps", name: "Apple Maps"),
        HandApp(id: "com.google.Maps", name: "Google Maps"),
        HandApp(id: "com.apple.calculator", name: "Calculator"),
    ]
}

/// What lies under the finger decides whether he may tap. Anything unclear is left to the owner.
enum HandRules {
    enum Refusal: String, Codable, CaseIterable {
        case notYourApp, covered, turned, unknown, danger, typing, busy, failed

        /// Said after he has pointed at the spot.
        var line: String {
            switch self {
            case .danger: return "That one I leave to you, master."
            case .typing: return "You do the typing, master."
            case .notYourApp: return "I may not tap in this app, master. Please tap it yourself."
            case .covered, .turned, .unknown, .busy, .failed: return "Please tap it yourself, master."
            }
        }
    }

    struct Thing: Equatable {
        enum Kind: Equatable { case button, text, field, secure, key, alert, other }
        var kind: Kind
        var label = ""
        var identifier = ""
    }

    /// nil: he may tap. `things` are all that lie under the finger, outermost first.
    static func refusal(says: String, things: [Thing], drawn: Bool) -> Refusal? {
        if things.contains(where: { $0.kind == .alert }) { return .covered }
        if things.contains(where: { $0.kind == .secure || $0.kind == .key }) { return .typing }
        if ([says] + things.flatMap { [$0.label, $0.identifier] }).contains(where: isDangerous) { return .danger }
        // A button nobody named may do anything: a waste bin often has no name.
        if let button = things.last(where: { $0.kind == .button }), isBlank(button) { return .unknown }
        // Nor does the name of a row say what a nameless picture in it does.
        if !drawn, let inner = things.last(where: { $0.kind != .other }), isBlank(inner) { return .unknown }
        // The name must belong to something one can tap or read. That a named area lies around the spot says nothing.
        let named = things.contains { $0.kind != .other && !isBlank($0) } || things.last.map { !$0.label.isEmpty && !isBlank($0) } == true
        if !named && !drawn { return .unknown }
        return nil
    }

    private static func isBlank(_ thing: Thing) -> Bool {
        (thing.label + thing.identifier).allSatisfy { !$0.isLetter && !$0.isNumber }
    }

    static func isDangerous(_ text: String) -> Bool {
        let words = Self.words(text)
        return words.contains { word in stems.contains { word.hasPrefix($0) } || whole.contains(word) }
            || phrases.contains { (" " + words.joined(separator: " ") + " ").contains(" " + $0 + " ") }
    }

    /// Beginnings of words, so "Deleting", "Purchases" and "Subscription" count too.
    private static let stems = [
        "send", "resend", "publish", "submit", "purchas", "subscri", "unsubscri", "donat", "checkout", "transfer", "confirm",
        "delet", "remov", "eras", "trash", "discard", "reset", "password", "passcode", "passwort", "install", "uninstall",
        "resign", "repost", "retweet", "payment", "accept", "agree", "authori", "approv", "verif", "bank", "wallet", "upgrad",
        "reserv", "withdraw", "deposit", "redeem", "unfollow", "enabl", "disabl", "activat", "deactivat",
    ]
    private static let whole: Set<String> = [
        "reply", "replies", "pay", "pays", "buy", "buys", "buying", "post", "posts", "order", "orders", "comment", "share", "tweet", "bid", "bet", "tip",
        "call", "facetime", "allow", "pin", "otp", "captcha", "card", "account", "clear", "block", "report", "premium", "trial",
        "login", "logout", "signin", "signup", "signout", "bin", "draw", "abort", "empty",
        "book", "booked", "booking", "bookings", "rent", "rents", "rental", "sell", "sells", "selling", "swap", "hire", "ticket", "tickets", "gift",
        "join", "membership", "thanks", "follow", "invite", "invites", "challenge", "message", "messages", "email", "chat", "upload",
    ]
    private static let phrases = ["log in", "log out", "log off", "sign in", "sign out", "sign up", "sign off", "check out", "apple id", "give up", "turn on", "turn off", "continue with"]

    /// Small letters without accents, cut at everything that is no letter or number, and inside "sendButton".
    /// Letters from another alphabet that only look like ours turn a word dangerous: see `lookAlike`.
    static func words(_ text: String) -> [String] {
        var out: [String] = [], word = "", afterSmall = false
        func end() { if !word.isEmpty { out.append(word) }; word = "" }
        // Soft hyphens and other marks nobody sees must not cut a word in two.
        let seen = String(String.UnicodeScalarView(text.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint }))
        for c in seen.precomposedStringWithCompatibilityMapping {
            guard c.isLetter || c.isNumber else { end(); afterSmall = false; continue }
            if c.isUppercase && afterSmall { end() }
            word += String(c).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
            afterSmall = c.isLowercase
        }
        end()
        return out.map { lookAlike($0) ? "verify" : $0 }
    }

    private static func lookAlike(_ word: String) -> Bool {
        let scalars = word.unicodeScalars
        let latin = scalars.contains { ("a"..."z").contains($0) }
        return latin && scalars.contains { (0x0370...0x052F).contains($0.value) }
    }
}
