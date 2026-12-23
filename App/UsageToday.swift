import SwiftUI

/// How many questions went to each AI model today, and which models are resting after a limit.
/// Google does not tell the app what is left, so only what was seen here is counted.
/// The file holds numbers, dates and model names: never a word of a question or an answer.
final class UsageToday: @unchecked Sendable {
    static let shared = UsageToday()

    struct Tally: Codable, Equatable {
        var sent = 0, answered = 0
        var limit = 0, busy = 0, offline = 0, refused = 0, other = 0
        /// Over the answered ones.
        var seconds = 0.0, slowest = 0.0
        /// How many had been used when Google said the day's limit was reached.
        var limitAt: Int?
        /// One that never reached the internet used nothing.
        var used: Int { sent - offline }
        var failed: Int { limit + busy + refused + other }
    }

    struct Block: Codable, Equatable {
        var since: Date
        var until: Date
        var daily: Bool
        /// From a limit, not from failures.
        var limit = false
        /// A clock set back ends it, so no model is left resting for days by mistake.
        func holds(_ now: Date) -> Bool { now >= since.addingTimeInterval(-60) && now < until }
    }

    private struct State: Codable {
        /// Day, then "service:model".
        var days: [String: [String: Tally]] = [:]
        var blocks: [String: Block] = [:]
        var failures: [String: Int] = [:]
    }

    enum Failure: Equatable {
        case limit(daily: Bool, retry: TimeInterval?)
        case busy, offline, refused, other
    }

    static let kept = 14
    static let shortRest: TimeInterval = 60, longestRest: TimeInterval = 3600, failureRest: TimeInterval = 120

    private let lock = NSLock()
    private let file: URL
    private let local: TimeZone
    /// nil until the file has been read; while the iPhone is locked it can't be.
    private var state: State?
    private var held: [(inout State) -> Void] = []

    init(file: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ultron/usage-today.json"), local: TimeZone = .current) {
        self.file = file
        self.local = local
    }

    func erase() {
        lock.lock(); defer { lock.unlock() }
        (state, held) = (State(), [])
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: the day

    /// Gemini's day ends at midnight in California, winter and summer; the others' at midnight here.
    private func calendar(_ p: Provider) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = p == .gemini ? TimeZone(identifier: "America/Los_Angeles")! : local
        return c
    }
    private func day(_ p: Provider, _ date: Date) -> String {
        let d = calendar(p).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", d.year!, d.month!, d.day!)
    }
    func dayEnd(_ p: Provider, after date: Date) -> Date {
        let c = calendar(p)
        return c.date(byAdding: .day, value: 1, to: c.startOfDay(for: date))!
    }

    private static func key(_ p: Provider, _ model: String) -> String { "\(p.rawValue):\(model)" }
    private static func parts(_ key: String) -> (service: Provider, model: String)? {
        let s = key.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard s.count == 2, let p = Provider(rawValue: String(s[0])) else { return nil }
        return (p, String(s[1]))
    }

    // MARK: counting

    /// Every request to an AI model goes through here.
    /// `retried`: a word in a 400 after which the caller asks again without the setting; that try is not a question.
    func counted(_ p: Provider, _ model: String, retried: String? = nil, now: () -> Date = { Date() },
                 _ request: () async throws -> (Int, Data)) async throws -> (Int, Data) {
        let start = now(), day = day(p, start), key = Self.key(p, model)
        change(start) { $0.days[day, default: [:]][key, default: Tally()].sent += 1 }
        do {
            let reply = try await request()
            let end = now()
            if reply.0 == 400, let retried, String(decoding: reply.1, as: UTF8.self).lowercased().contains(retried) {
                change(end) { $0.days[day]?[key]?.sent -= 1 }
            }
            else if reply.0 == 200 { answered(p, key, day, seconds: max(0, end.timeIntervalSince(start)), now: end) }
            else { failed(p, key, day, Self.failure(reply.0, reply.1), now: end) }
            return reply
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let e = error as? JarvisError
            failed(p, key, day, e?.why == Net.tooSlow ? .busy : e != nil ? .offline : .other, now: now())
            throw error
        }
    }

    private func answered(_ p: Provider, _ key: String, _ day: String, seconds: Double, now: Date) {
        change(now) {
            var t = $0.days[day]?[key] ?? Tally()
            t.answered += 1
            t.seconds += seconds
            t.slowest = max(t.slowest, seconds)
            $0.days[day, default: [:]][key] = t
            $0.blocks[key] = nil
            $0.failures[key] = nil
        }
    }

    private func failed(_ p: Provider, _ key: String, _ day: String, _ kind: Failure, now: Date) {
        let dayEnd = dayEnd(p, after: now)
        change(now) { s in
            var t = s.days[day]?[key] ?? Tally()
            var rest: Block?
            switch kind {
            case .limit(let daily, let retry):
                t.limit += 1
                if daily && t.limitAt == nil { t.limitAt = t.used - t.limit }
                let short = min(max(retry ?? Self.shortRest, 1), Self.longestRest)
                rest = Block(since: now, until: daily ? dayEnd : now.addingTimeInterval(short), daily: daily, limit: true)
            case .busy: t.busy += 1
            case .other: t.other += 1
            // Neither says anything about the model.
            case .offline: t.offline += 1
            case .refused: t.refused += 1
            }
            if kind == .busy || kind == .other {
                s.failures[key, default: 0] += 1
                if s.failures[key]! >= 2 { rest = Block(since: now, until: now.addingTimeInterval(Self.failureRest), daily: false) }
            } else if kind != .offline && kind != .refused {
                s.failures[key] = nil
            }
            s.days[day, default: [:]][key] = t
            // A shorter rest never cuts a longer one.
            if let rest, !(s.blocks[key].map { $0.holds(now) && $0.until > rest.until } ?? false) { s.blocks[key] = rest }
        }
    }

    /// The kind of failure, in the order LLM.httpError reads it.
    static func failure(_ status: Int, _ data: Data) -> Failure {
        let t = String(decoding: data, as: UTF8.self).lowercased()
        if status == 401 || status == 402 || status == 403 || t.contains("api key not valid") || t.contains("invalid api key")
            || t.contains("invalid x-api-key") || t.contains("incorrect api key") || (status == 400 && t.contains("credit balance")) || ContextBudget.tooLong(status, t) { return .refused }
        if status == 429 || t.contains("quota") || t.contains("rate limit") || t.contains("resource_exhausted") || (status == 400 && t.contains("usage limit")) {
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let details = (body?["error"] as? [String: Any])?["details"] as? [[String: Any]] ?? []
            let quotas = details.flatMap { [$0] + ($0["violations"] as? [[String: Any]] ?? []) }.compactMap { $0["quotaId"] as? String }
            let retry = details.compactMap { ($0["retryDelay"] as? String).flatMap { Double($0.dropLast()) } }.first
            return .limit(daily: quotas.contains { $0.contains("PerDay") }, retry: retry.flatMap { $0.isFinite ? $0 : nil })
        }
        return status >= 500 || status == 0 ? .busy : .other
    }

    // MARK: leaving a used-up model alone

    /// The models worth asking, as places in `models`, in order. `chosen` is asked even when resting.
    /// When all are resting, only the one free soonest is asked. `asks`: false for a model the spend meter
    /// would refuse, which is no way round a resting one.
    func queue(_ p: Provider, _ models: [String], from start: Int = 0, chosen: String = "", now: Date = Date(),
               asks: (String) -> Bool = { _ in true }) -> [Int] {
        let all = Array(start..<max(start, models.count))
        lock.lock(); defer { lock.unlock() }
        let blocks = readLocked(now).blocks
        func until(_ i: Int) -> Date? { blocks[Self.key(p, models[i])].flatMap { $0.holds(now) ? $0.until : nil } }
        let free = all.filter { models[$0] == chosen || (until($0) == nil && asks(models[$0])) }
        if !free.isEmpty { return free }
        let resting = all.filter { until($0) != nil }
        if let i = resting.filter({ asks(models[$0]) }).min(by: { until($0)! < until($1)! }) { return [i] }
        // The meter takes none: the rest are tried so that it says why.
        let others = all.filter { until($0) == nil }
        if !others.isEmpty { return others }
        return resting.min { until($0)! < until($1)! }.map { [$0] } ?? []
    }

    /// What to say instead of `e` when resting models are why nothing answered: when one is likely to work again.
    func restated(_ e: JarvisError, _ p: Provider, _ models: [String], now: Date = Date()) -> JarvisError {
        lock.lock()
        let blocks = readLocked(now).blocks
        lock.unlock()
        let resting = models.compactMap { m in blocks[Self.key(p, m)].flatMap { $0.holds(now) ? $0 : nil } }
        let untils = resting.map(\.until)
        var out = e
        out.limit = e.next && resting.contains(where: \.limit)
        // Without `why`, a model refused by the spend meter must not hide the limit on the others.
        guard e.next, !e.gone, let soonest = untils.min(), untils.count == models.count || e.why == nil else { return out }
        let who = p.short.prefix(1).uppercased() + p.short.dropFirst()
        out.message = "\(who) can't take my questions just now, master. It is likely to work again at \(clock(soonest))."
        out.why = e.why ?? (resting.contains(where: \.limit) ? "is at its usage limit" : "isn't working right now")
        out.back = "\(who) is likely to work again at \(clock(soonest))."
        return out
    }

    /// A new key may belong to another account, so nothing rests on the old one's limits.
    func forgetRests(_ p: Provider, now: Date = Date()) {
        change(now) { s in
            s.blocks = s.blocks.filter { !$0.key.hasPrefix(p.rawValue + ":") }
            s.failures = s.failures.filter { !$0.key.hasPrefix(p.rawValue + ":") }
        }
    }

    // MARK: words

    func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = local
        f.dateFormat = "h:mm a"
        f.amSymbol = "am"
        f.pmSymbol = "pm"
        return f.string(from: date)
    }

    /// "gemini-3.6-flash" is "Gemini 3.6 Flash"; a name of another shape is left as it is.
    static func title(_ model: String) -> String {
        guard !model.contains("/") && !model.contains(":") else { return model }
        var words: [String] = []
        for w in model.split(separator: "-").map(String.init) {
            if w.allSatisfy(\.isNumber), let last = words.last, last.allSatisfy(\.isNumber) { words[words.count - 1] = last + "." + w }
            else { words.append(w == "gpt" ? "GPT" : w.prefix(1).uppercased() + w.dropFirst()) }
        }
        return words.joined(separator: " ")
    }

    struct Line: Equatable, Identifiable {
        var id: String
        var service: Provider
        var model: String
        var tally: Tally
        var block: Block?
    }

    /// Today's models, by name; nil when the file can't be read just now.
    func today(now: Date = Date()) -> [Line]? {
        lock.lock(); defer { lock.unlock() }
        let s = readLocked(now)
        guard state != nil else { return nil }
        var keys = Set(s.blocks.filter { $0.value.holds(now) }.keys)
        for p in Provider.allCases { keys.formUnion((s.days[day(p, now)] ?? [:]).keys.filter { $0.hasPrefix(p.rawValue + ":") }) }
        return keys.sorted().compactMap { key in
            guard let (p, model) = Self.parts(key) else { return nil }
            return Line(id: key, service: p, model: model, tally: s.days[day(p, now)]?[key] ?? Tally(),
                        block: s.blocks[key].flatMap { $0.holds(now) ? $0 : nil })
        }
    }

    func words(_ l: Line) -> (title: String, detail: String) {
        let t = l.tally
        var title = "\(Self.title(l.model)): \(t.used) question\(t.used == 1 ? "" : "s"), \(t.failed) failed"
        if t.answered > 0 { title += String(format: ", %.1f seconds on average", t.seconds / Double(t.answered)) }
        var detail: [String] = []
        if let b = l.block {
            if b.daily { detail.append("Limit reached" + (t.limitAt.map { " at \($0) today" } ?? "") + ", back at \(clock(b.until)).") }
            else { detail.append("Resting until \(clock(b.until)).") }
        }
        if t.answered > 0 { detail.append(String(format: "Slowest %.1f seconds.", t.slowest)) }
        let kinds = [(t.limit, "limit"), (t.busy, "busy"), (t.refused, "refused"), (t.other, "other"), (t.offline, "no internet")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        if !kinds.isEmpty { detail.append("Failures: " + kinds.joined(separator: ", ") + ".") }
        return (title, detail.joined(separator: " "))
    }

    /// The answer to "how many questions have I used today" and "how many are left"; nil for anything else.
    /// `words`: lower case, without punctuation or the butler's name. Needs no internet.
    func answer(to words: String, home: Provider = Settings.shared.provider, now: Date = Date()) -> String? {
        func says(_ pattern: String) -> Bool { words.range(of: "^how many (?:more )?(?:ai )?(?:questions|requests) \(pattern)(?: so far)?(?: for)?(?: today)?$", options: .regularExpression) != nil }
        let left = says("(?:are |do i have |have i got |have we got |do we have )?(?:left|remaining)")
            || says("(?:can|may) (?:i|we) (?:still )?(?:ask|use)(?: you)?")
        guard left || says("(?:have i|have we|have you|did i|did we|did you) (?:used|asked|use|ask)(?: you)?(?: up)?") else { return nil }
        guard let lines = today(now: now) else { return "I can't read today's count just now, master." }
        var by: [(service: Provider, used: Int)] = []
        for l in lines where l.tally.used > 0 {
            if let i = by.firstIndex(where: { $0.service == l.service }) { by[i].used += l.tally.used }
            else { by.append((l.service, l.tally.used)) }
        }
        let total = by.reduce(0) { $0 + $1.used }
        var count = "I have sent \(total) question\(total == 1 ? "" : "s") today"
        if by.count > 1 { count += ": " + by.map { "\($0.used) to \($0.service.short)" }.joined(separator: ", ") }
        let google = home == .gemini || by.contains { $0.service == .gemini }
        let unknown = google ? "Google doesn't publish what is left for this key." : "I can't see what is left for this key."
        var out = left ? "I can't tell, master. \(unknown) \(count)." : "\(count), master. \(unknown)"
        let backs = lines.compactMap { $0.block?.daily == true ? $0.block?.until : nil }
        if let back = backs.min() {
            out += backs.count == 1 ? " One model has reached its daily limit; it is back at \(clock(back))."
                : " \(backs.count) models have reached their daily limit; the first is back at \(clock(back))."
        }
        return out
    }

    // MARK: the file

    /// Caller holds `lock`. A damaged file starts at zero; one that can't be read is left alone.
    private func readLocked(_ now: Date) -> State {
        if let state { return state }
        var s = State()
        if FileManager.default.fileExists(atPath: file.path) {
            guard let data = try? Data(contentsOf: file) else {
                for change in held { change(&s) }
                return s
            }
            s = (try? JSONDecoder().decode(State.self, from: data)) ?? State()
        }
        for change in held { change(&s) }
        held = []
        state = s
        return s
    }

    private func change(_ now: Date, _ edit: @escaping (inout State) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var s = readLocked(now)
        guard state != nil else { held.append(edit); return }
        edit(&s)
        // Fourteen days, counted both ways, so a clock set back loses nothing recent.
        for p in Provider.allCases {
            let oldest = day(p, now.addingTimeInterval(-Double(Self.kept - 1) * 86400)), newest = day(p, now.addingTimeInterval(Double(Self.kept - 1) * 86400))
            for (d, models) in s.days where d < oldest || d > newest {
                s.days[d] = models.filter { !$0.key.hasPrefix(p.rawValue + ":") }
            }
        }
        s.days = s.days.filter { !$0.value.isEmpty }
        s.blocks = s.blocks.filter { $0.value.holds(now) }
        state = s
        guard let data = try? JSONEncoder().encode(s) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        #if os(iOS)
        // Numbers only, and counted on a locked iPhone too.
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: file, options: [.atomic])
        #endif
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

/// Settings, Today.
struct UsageTodaySection: View {
    @State private var lines: [UsageToday.Line]? = []

    var body: some View {
        Section {
            if let lines {
                if lines.isEmpty { Text("No questions yet today.").foregroundStyle(.secondary) }
                ForEach(lines) { line in
                    let words = UsageToday.shared.words(line)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(words.title)
                        if !words.detail.isEmpty { Text(words.detail).font(.caption).foregroundStyle(.secondary) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                }
            } else {
                Text("I can't read today's count just now.").foregroundStyle(.secondary)
            }
        } header: {
            Text("Today")
        } footer: {
            Text("Counted on this iPhone only. One question from you may count more than once, for example when Alfred uses a tool. Google doesn't publish what is left for your key. Gemini's day ends at midnight in California.")
        }
        .onAppear { lines = UsageToday.shared.today() }
    }
}
