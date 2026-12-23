import Foundation
import Combine

/// User-initiated replies and urgent alerts pass through; only proactive chatter is queued.
enum FocusShieldPriority: Equatable {
    case normal
    case urgent
    case interactive
}

enum FocusShieldItemKind: Equatable {
    case chatter
    case note
}

struct FocusShieldItem: Identifiable, Equatable {
    let id: UUID
    let createdAt: Date
    let kind: FocusShieldItemKind
    let text: String

    init(id: UUID = UUID(), createdAt: Date, kind: FocusShieldItemKind, text: String) {
        self.id = id
        self.createdAt = createdAt
        self.kind = kind
        self.text = text
    }
}

enum FocusShieldEnqueueResult: Equatable {
    case queued
    case inactive
    case full
    case dropped
}

enum FocusShieldStartResult: Equatable {
    case started
    case alreadyActive(remainingMinutes: Int)
}

enum FocusShieldCommand: Equatable {
    case engage(minutes: Int?)
    case status
    case note(String)
    case standDown
    case badDuration

    /// Accept a leading wake word without stripping punctuation or case from a note's payload.
    static func parse(_ raw: String) -> FocusShieldCommand? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let wakePattern = #"^(?:(?:hey|okay|ok)\s+)?(?:alfred|jarvis|ultron)\b[,\s]*(.*)$"#
        if let regex = try? NSRegularExpression(pattern: wakePattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let payload = Range(match.range(at: 1), in: text) {
            text = String(text[payload]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let notePattern = #"^note this for later:\s*(.+)$"#
        if let regex = try? NSRegularExpression(pattern: notePattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let payload = Range(match.range(at: 1), in: text) {
            let note = String(text[payload]).trimmingCharacters(in: .whitespacesAndNewlines)
            return note.isEmpty ? nil : .note(note)
        }

        let command = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        if ["stand down", "drop the shield", "drop shield", "end focus shield", "disable focus shield"].contains(command) {
            return .standDown
        }
        if ["shield status", "how long left"].contains(command) { return .status }

        let prefixes = [
            "focus shield",
            "lock down the lab",
            "lock down lab",
            "protocol zero",
            "do not disturb me"
        ]
        for prefix in prefixes {
            if command == prefix { return .engage(minutes: nil) }
            guard command.hasPrefix(prefix) else { continue }

            let suffix = command.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            guard suffix.hasPrefix("for ") else { continue }
            let durationText = String(suffix.dropFirst(4))
            let durationPattern = #"^([0-9]+)\s+(minutes?|mins?|hours?|hrs?)$"#
            guard let regex = try? NSRegularExpression(pattern: durationPattern),
                  let match = regex.firstMatch(in: durationText, range: NSRange(durationText.startIndex..., in: durationText)),
                  let amountRange = Range(match.range(at: 1), in: durationText),
                  let unitRange = Range(match.range(at: 2), in: durationText),
                  let amount = Int(durationText[amountRange]) else {
                return .badDuration
            }

            let unit = String(durationText[unitRange])
            let minutes = unit.hasPrefix("hour") || unit.hasPrefix("hr") ? amount * 60 : amount
            return (1...240).contains(minutes) ? .engage(minutes: minutes) : .badDuration
        }

        if prefixes.contains(where: { command.hasPrefix($0 + " for ") }) { return .badDuration }
        return nil
    }
}

/// Deterministic state machine: time is supplied by callers so expiry is easy to test.
struct FocusShieldState: Equatable {
    static let maximumQueuedItems = 50
    static let maximumItemLength = 500
    static let defaultDurationMinutes = 25

    private(set) var startedAt: Date?
    private(set) var deadline: Date?
    private(set) var queuedItems: [FocusShieldItem] = []
    private(set) var droppedChatter = 0
    private(set) var pendingUnlockDigest = false

    func isActive(now: Date) -> Bool {
        guard startedAt != nil else { return false }
        return deadline.map { now < $0 } ?? true
    }

    func remainingMinutes(now: Date) -> Int? {
        guard isActive(now: now), let deadline else { return nil }
        return max(0, Int(ceil(deadline.timeIntervalSince(now) / 60)))
    }

    mutating func activate(now: Date, durationMinutes: Int = defaultDurationMinutes) -> FocusShieldStartResult {
        guard (1...240).contains(durationMinutes) else {
            return .alreadyActive(remainingMinutes: 0)
        }
        if isActive(now: now) {
            return .alreadyActive(remainingMinutes: remainingMinutes(now: now) ?? 0)
        }
        startedAt = now
        deadline = now.addingTimeInterval(TimeInterval(durationMinutes * 60))
        return .started
    }

    mutating func enqueueChatter(_ text: String, now: Date) -> FocusShieldEnqueueResult {
        guard isActive(now: now) else { return .inactive }
        return enqueue(FocusShieldItem(createdAt: now, kind: .chatter, text: text))
    }

    mutating func enqueueNote(_ text: String, now: Date) -> FocusShieldEnqueueResult {
        guard isActive(now: now) else { return .inactive }
        return enqueue(FocusShieldItem(createdAt: now, kind: .note, text: text))
    }

    private mutating func enqueue(_ item: FocusShieldItem) -> FocusShieldEnqueueResult {
        let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .full }

        if queuedItems.count >= Self.maximumQueuedItems {
            if let oldestChatter = queuedItems.firstIndex(where: { $0.kind == .chatter }) {
                queuedItems.remove(at: oldestChatter)
                droppedChatter += 1
            } else if item.kind == .chatter {
                droppedChatter += 1
                return .dropped
            } else {
                return .full
            }
        }

        queuedItems.append(FocusShieldItem(
            id: item.id,
            createdAt: item.createdAt,
            kind: item.kind,
            text: String(trimmed.prefix(Self.maximumItemLength))
        ))
        return .queued
    }

    /// Always disarms the shield. While locked, the queue remains in memory and only counts are returned.
    mutating func standDown(now: Date, isLocked: Bool) -> String? {
        guard startedAt != nil else { return nil }
        startedAt = nil
        deadline = nil

        if isLocked && (!queuedItems.isEmpty || droppedChatter > 0) {
            pendingUnlockDigest = true
            return FocusShieldDigest.redacted(itemCount: queuedItems.count, dropped: droppedChatter)
        }

        let digest = FocusShieldDigest.detailed(items: queuedItems, droppedChatter: droppedChatter)
        clearQueue()
        return digest
    }

    mutating func expire(now: Date, isLocked: Bool) -> String? {
        guard let deadline, now >= deadline else { return nil }
        return standDown(now: now, isLocked: isLocked)
    }

    /// Returns the full digest only after the device is unlocked.
    mutating func releasePendingDigest(isLocked: Bool) -> String? {
        guard !isLocked, pendingUnlockDigest else { return nil }
        let digest = FocusShieldDigest.detailed(items: queuedItems, droppedChatter: droppedChatter)
        clearQueue()
        return digest
    }

    private mutating func clearQueue() {
        queuedItems = []
        droppedChatter = 0
        pendingUnlockDigest = false
    }
}

enum FocusShieldDigest {
    static func detailed(items: [FocusShieldItem], droppedChatter: Int) -> String {
        guard !items.isEmpty || droppedChatter > 0 else {
            return "Shield down, master. Quiet watch — nothing piled up."
        }

        let notes = items.filter { $0.kind == .note }.count
        let updates = items.filter { $0.kind == .chatter }.count + droppedChatter
        var counts: [String] = []
        if notes > 0 { counts.append("\\(notes) \\(notes == 1 ? "note" : "notes")") }
        if updates > 0 { counts.append("\\(updates) \\(updates == 1 ? "update" : "updates")") }
        let summary = counts.joined(separator: " and ")

        let preview = items.prefix(3).map { item in
            let label = item.kind == .note ? "Note" : "Update"
            let clean = item.text.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
            return "\\(label): \\(clean)"
        }.joined(separator: "; ")

        var extra: [String] = []
        let remaining = max(0, items.count - 3)
        if remaining > 0 { extra.append("\\(remaining) more held") }
        if droppedChatter > 0 { extra.append("\\(droppedChatter) older updates dropped to protect your notes") }
        let suffix = extra.isEmpty ? "" : " " + extra.joined(separator: "; ") + "."
        return "Shield down, master. While you were away: \\(summary). \\(preview).\\(suffix)"
    }

    static func redacted(itemCount: Int, dropped: Int) -> String {
        let total = itemCount + dropped
        return "Shield down, master. \\(total) private items held. Unlock and I shall read them."
    }
}

/// Owns the pure state and an expiry timer. A foreground check covers iOS suspending background timers.
@MainActor
final class FocusShieldController: ObservableObject {
    @Published private(set) var state = FocusShieldState()
    var onAutomaticStandDown: ((String) -> Void)?
    private var expiryTask: Task<Void, Never>?

    var isActive: Bool { state.isActive(now: Date()) }

    func statusLine(now: Date = Date()) -> String {
        guard let minutes = state.remainingMinutes(now: now) else {
            return "The shield is already down, master."
        }
        return "Shield is up, master — \\(minutes) \\(minutes == 1 ? "minute" : "minutes") remaining."
    }

    func activate(minutes: Int?, now: Date = Date()) -> FocusShieldStartResult {
        expireIfNeeded(now: now)
        let duration = minutes ?? FocusShieldState.defaultDurationMinutes
        let result = state.activate(now: now, durationMinutes: duration)
        guard result == .started else { return result }

        expiryTask?.cancel()
        let nanoseconds = UInt64(duration) * 60_000_000_000
        expiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.expireIfNeeded(now: Date())
        }
        return result
    }

    @discardableResult
    func hold(_ line: String, priority: FocusShieldPriority = .normal, now: Date = Date()) -> Bool {
        expireIfNeeded(now: now)
        guard priority == .normal else { return false }
        let result = state.enqueueChatter(line, now: now)
        return result == .queued || result == .dropped
    }

    func queueNote(_ text: String, now: Date = Date()) -> FocusShieldEnqueueResult {
        expireIfNeeded(now: now)
        return state.enqueueNote(text, now: now)
    }

    func standDown(now: Date = Date()) -> String? {
        expiryTask?.cancel()
        expiryTask = nil
        return state.standDown(now: now, isLocked: DeviceLock.isLocked)
    }

    func releasePendingDigest() -> String? {
        state.releasePendingDigest(isLocked: DeviceLock.isLocked)
    }

    func appBecameActive(now: Date = Date()) {
        expireIfNeeded(now: now)
    }

    private func expireIfNeeded(now: Date) {
        guard let digest = state.expire(now: now, isLocked: DeviceLock.isLocked) else { return }
        expiryTask?.cancel()
        expiryTask = nil
        onAutomaticStandDown?(digest)
    }
}
