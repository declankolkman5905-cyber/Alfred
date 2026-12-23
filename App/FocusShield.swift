import Foundation
import Combine

/// Urgent lines bypass Focus Shield. Ordinary assistant chatter is queued for the owner's return.
enum FocusShieldPriority: Equatable {
    case normal
    case urgent
    case interactive
}

enum FocusShieldCommand: Equatable {
    case engage(minutes: Int?)
    case standDown

    /// Receives Assistant.nameless(_:) output, so wake words, punctuation and "master" are already removed.
    static func parse(_ words: String) -> FocusShieldCommand? {
        let text = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if ["stand down", "stand down focus shield", "disable focus shield"].contains(text) {
            return .standDown
        }

        let pattern = #"^lock down (?:the )?lab(?: for ([0-9]{1,3}) (minutes?|mins?|hours?|hrs?))?$"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }

        guard match.range(at: 1).location != NSNotFound,
              let amountRange = Range(match.range(at: 1), in: text),
              let unitRange = Range(match.range(at: 2), in: text),
              let amount = Int(text[amountRange]) else {
            return .engage(minutes: nil)
        }

        let unit = String(text[unitRange])
        let minutes = unit.hasPrefix("hour") || unit.hasPrefix("hr") ? amount * 60 : amount
        guard (1...240).contains(minutes) else { return nil }
        return .engage(minutes: minutes)
    }
}

/// Pure state and digest rules. The clock is injected by callers so expiry can be tested deterministically.
struct FocusShieldState: Equatable {
    static let maximumQueuedLines = 24
    static let maximumLineLength = 240

    private(set) var startedAt: Date?
    private(set) var deadline: Date?
    private(set) var queuedLines: [String] = []
    private(set) var omittedLines = 0

    func isActive(now: Date) -> Bool {
        guard startedAt != nil else { return false }
        return deadline.map { now < $0 } ?? true
    }

    mutating func activate(now: Date, durationMinutes: Int?) {
        if !isActive(now: now) {
            queuedLines = []
            omittedLines = 0
            startedAt = now
        }
        if let durationMinutes, durationMinutes > 0 {
            deadline = now.addingTimeInterval(TimeInterval(durationMinutes * 60))
        } else {
            deadline = nil
        }
    }

    /// Returns true only when a normal-priority line was actually held.
    mutating func enqueue(_ line: String, priority: FocusShieldPriority, now: Date) -> Bool {
        guard priority == .normal, isActive(now: now) else { return false }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if queuedLines.count == Self.maximumQueuedLines {
            queuedLines.removeFirst()
            omittedLines += 1
        }
        queuedLines.append(String(trimmed.prefix(Self.maximumLineLength)))
        return true
    }

    /// Manual stand-down returns the local digest and clears the shield.
    mutating func standDown(now: Date) -> String? {
        guard startedAt != nil else { return nil }
        let digest = FocusShieldDigest.make(lines: queuedLines, omitted: omittedLines)
        clear()
        return digest
    }

    /// Automatic expiry uses exactly the same digest as manual stand-down.
    mutating func expire(now: Date) -> String? {
        guard let deadline, now >= deadline else { return nil }
        return standDown(now: now)
    }

    private mutating func clear() {
        startedAt = nil
        deadline = nil
        queuedLines = []
        omittedLines = 0
    }
}

enum FocusShieldDigest {
    static func make(lines: [String], omitted: Int) -> String {
        let total = lines.count + omitted
        guard total > 0 else {
            return "Focus Shield is down, master. Nothing was held."
        }

        let first = lines.prefix(3).enumerated().map { index, line in
            let clean = line.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
            return "\(index + 1): \(clean)"
        }.joined(separator: "; ")
        let remaining = max(0, total - min(lines.count, 3))
        let more = remaining > 0 ? " And \(remaining) more, master." : ""
        let noun = total == 1 ? "update" : "updates"
        return "Focus Shield is down, master. I held \(total) non-urgent \(noun). \(first).\(more)"
    }
}

/// Main-actor owner of the state and its optional in-app expiry timer.
/// iOS may suspend timers in the background; appBecameActive() checks the injected deadline on return.
@MainActor
final class FocusShieldController: ObservableObject {
    @Published private(set) var state = FocusShieldState()
    var onAutomaticStandDown: ((String) -> Void)?
    private var expiryTask: Task<Void, Never>?

    var isActive: Bool { state.isActive(now: Date()) }

    func activate(minutes: Int?, now: Date = Date()) {
        expireIfNeeded(now: now)
        state.activate(now: now, durationMinutes: minutes)
        expiryTask?.cancel()
        expiryTask = nil

        guard let minutes, minutes > 0 else { return }
        let nanoseconds = UInt64(minutes) * 60_000_000_000
        expiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.expireIfNeeded(now: Date())
        }
    }

    @discardableResult
    func hold(_ line: String, priority: FocusShieldPriority = .normal, now: Date = Date()) -> Bool {
        expireIfNeeded(now: now)
        return state.enqueue(line, priority: priority, now: now)
    }

    func standDown(now: Date = Date()) -> String? {
        expiryTask?.cancel()
        expiryTask = nil
        return state.standDown(now: now)
    }

    func appBecameActive(now: Date = Date()) {
        expireIfNeeded(now: now)
    }

    private func expireIfNeeded(now: Date) {
        guard let digest = state.expire(now: now) else { return }
        expiryTask?.cancel()
        expiryTask = nil
        onAutomaticStandDown?(digest)
    }
}
