import Foundation

/// Which addresses a server of the owner's own may have. Pure.
enum ServerAddress {
    static let invalid = "The custom server address must be a valid HTTP or HTTPS URL without embedded credentials."
    static let needsHTTPS = "Plain http works only for a computer on your own network. Any other server needs an https address."
    static let keyNeedsHTTPS = "A custom server that uses an API key must use HTTPS."

    /// Why nothing is sent to this address; nil when it may be used. `keyed`: an API key would go along.
    static func problem(_ address: String, keyed: Bool) -> String? {
        let a = address.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        // Escapes, backslashes and other alphabets can make a host look like another one.
        guard !a.isEmpty, a.allSatisfy({ $0.isASCII && !$0.isWhitespace && !"%\\@?#".contains($0) }),
              let u = URLComponents(string: a), let url = URL(string: a), let scheme = u.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = u.host?.lowercased(), !host.isEmpty, u.user == nil, u.password == nil,
              bare(url.host?.lowercased() ?? "") == bare(host) else { return invalid }
        if scheme == "https" { return nil }
        if keyed { return keyNeedsHTTPS }
        return isOwnNetwork(bare(host)) ? nil : needsHTTPS
    }

    private static func bare(_ host: String) -> String {
        host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
    }

    /// This Mac's own network: localhost, *.local, the private IPv4 ranges and fd00::/8. Only the plain spelling of an address counts.
    static func isOwnNetwork(_ host: String) -> Bool {
        if host == "localhost" { return true }
        if host.contains(":") {
            var a = in6_addr()
            guard inet_pton(AF_INET6, host, &a) == 1 else { return false }
            let bytes = withUnsafeBytes(of: &a) { Array($0) }
            return bytes[0] == 0xfd || bytes == Array(repeating: 0, count: 15) + [1]
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "local" {
            return parts.count > 1 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }
        }
        let n = parts.compactMap { p in p.allSatisfy(\.isNumber) ? UInt8(p).flatMap { String($0) == p ? $0 : nil } : nil }
        guard parts.count == 4, n.count == 4 else { return false }
        return n[0] == 127 || n[0] == 10 || (n[0] == 172 && (16...31).contains(n[1])) || (n[0] == 192 && n[1] == 168)
    }
}

/// The small local AI for everyday talk. It gets the question and a few harmless exchanges: no tools, memories,
/// names, places or private text. When it doesn't answer well at once, the next service gets the same question.
enum LocalBrain {
    static let suggestedAddress = "http://<your computer>:11434/v1"
    static let suggestedModel = "qwen3:0.6b"
    static let outputCap: UInt64 = 300
    /// Seconds for the whole answer. For tests.
    @TaskLocal static var patience: Double = 4

    /// Only a form of address goes along: what the owner is called may be a name.
    static func system(callMe: String) -> String {
        let wanted = callMe.trimmingCharacters(in: .whitespaces).lowercased()
        let address = ["sir", "madam", "ma'am", "master", "miss", "my lord", "my lady", "boss"].first { $0 == wanted }
        // "/no_think" is Qwen's own switch; thinking would use up the short answer.
        return "You are a courteous British butler making small talk. Your answer is spoken aloud: one or two short sentences of plain English, no lists and no symbols. "
            + (address.map { "Address the user as \($0)." } ?? "Use no honorific such as sir or madam.")
            + " You cannot do things, look things up or remember anything, so never say that you did. If you are not sure of a fact, say so. /no_think"
    }

    static func conversation(_ request: String, stop: ModelChoice.Stop, earlier: [Turn]) -> Conversation {
        let c = Conversation(system: system(callMe: Settings.shared.callMe), tools: [], stop: stop)
        c.noTools = true
        c.budget = ContextBudget.budget(service: stop.service, models: stop.models, local: true, small: Settings.shared.smallBudget)
        let room = c.budget - ContextBudget.tokens(c.system)
        let question = ContextBudget.cut(request, tokens: max(room, c.budget / 2))
        let short = earlier.filter(isHarmless).suffix(3).map { t -> Turn in
            var t = t
            (t.u, t.a) = (String(t.u.prefix(300)), String(t.a.prefix(300)))
            return t
        }
        for t in ContextBudget.newest(short, room: room - ContextBudget.tokens(question)) {
            c.msgs.append(LLM.hist("user", t.u, for: stop.service))
            c.msgs.append(LLM.hist("assistant", t.a, for: stop.service))
        }
        c.msgs.append(LLM.hist("user", question, for: stop.service))
        return c
    }

    /// Nothing private, no memories in view, nobody else's words. Unknown counts as not harmless.
    static func isHarmless(_ t: Turn) -> Bool { !t.staysPrivate && !t.mayRepeatMemories && !t.carriesOthersWords }

    /// One call, of whichever service. The local AI has `patience` seconds and has to give a whole, readable answer.
    static func call(_ c: Conversation, _ model: @escaping (Conversation) async throws -> LLMReply) async throws -> LLMReply {
        guard c.stop.kind == .local else { return try await model(c) }
        do {
            let limit = patience
            let r = try await withThrowingTaskGroup(of: LLMReply.self) { group in
                group.addTask { try await model(c) }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                    throw JarvisError(message: Net.tooSlow)
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw CancellationError() }
                return first
            }
            guard let text = answer(r) else { throw JarvisError(message: "No usable answer.") }
            note(failed: false)
            return LLMReply(text: text, calls: [])
        } catch {
            // The owner pressed Stop: nobody else is asked, and the local AI is not to blame.
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            note(failed: true)
            throw JarvisError(message: "The small local AI didn't answer.", why: "didn't answer")
        }
    }

    /// The spoken part of a reply without Qwen's thinking; nil when it is empty, cut off or garbled.
    static func answer(_ r: LLMReply) -> String? {
        guard r.calls.isEmpty, r.ending == nil else { return nil }
        var t = RX.replace("<think>.*?</think>", r.text, with: "")
        // Some servers leave out the opening tag.
        if let end = t.range(of: "</think>", options: [.caseInsensitive, .backwards]) { t = String(t[end.upperBound...]) }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        let garbled = ["<think", "<|", "|>", "<tool_call", "\u{FFFD}"].contains { t.lowercased().contains($0) }
        return garbled || !t.contains(where: \.isLetter) ? nil : t
    }

    // MARK: rest after failures

    struct Health {
        private var failures = 0
        private var until = Date.distantPast
        func rests(at now: Date) -> Bool { now < until }
        mutating func note(failed: Bool, at now: Date) {
            failures = failed ? failures + 1 : 0
            if !failed { until = .distantPast }
            if failures >= 2 { (failures, until) = (0, now.addingTimeInterval(300)) }
        }
    }
    private static let lock = NSLock()
    private static var health = Health()
    static var rests: Bool { lock.lock(); defer { lock.unlock() }; return health.rests(at: Date()) }
    static func note(failed: Bool) { lock.lock(); defer { lock.unlock() }; health.note(failed: failed, at: Date()) }
}
