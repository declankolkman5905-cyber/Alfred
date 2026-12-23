import Foundation

/// How much of a conversation goes to an AI, by size. There is no tokenizer, so the estimate is careful. Pure.
enum ContextBudget {
    /// The context assumed for a model that isn't in the table.
    static let careful = 16_000
    /// No question needs more, and every token costs time.
    static let most = 16_000
    /// For the owner's own server (on top of the rules) and the small local AI, unless set.
    static let small = 2_000
    static let contexts: [(prefix: String, tokens: Int)] = [("gemini-", 1_000_000), ("gpt-5", 400_000), ("claude-", 200_000)]
    static let missing = "[Cut for length: the rest is missing and you have not seen it.]"
    static let memoriesLeftOut = "(Other memories are left out for length.)"

    static func context(_ model: String) -> Int { contexts.first { model.hasPrefix($0.prefix) }?.tokens ?? careful }

    /// Tokens for the system prompt and the conversation. Of several models the smallest counts, as any may answer.
    /// The tools' descriptions are not part of it.
    static func budget(service: Provider, models: [String], local: Bool, small: Int) -> Int {
        if local || service == .custom { return min(max(small, 500), 100_000) }
        if service == .groq { return SecondAI.groqBudget }
        return min(most, (models.map(context).min() ?? careful) / 2)
    }

    /// Thirds of a token: three Latin characters make one token, any other sign is one by itself.
    private static func thirds(_ c: Character) -> Int {
        c.unicodeScalars.reduce(0) { $0 + ($1.value < 0x250 || (0x2000...0x206F).contains($1.value) ? 1 : 3) }
    }
    static func tokens(_ s: String) -> Int { (s.reduce(0) { $0 + thirds($1) } + 2) / 3 }

    /// The size of messages in a service's own form. Pictures are counted apart (SpendEstimate), so not here.
    static func size(_ value: Any) -> Int {
        if let s = value as? String { return tokens(s) }
        if let a = value as? [Any] { return a.reduce(0) { $0 + size($1) } }
        guard let d = value as? [String: Any] else { return 1 }
        let apart = ["inlineData", "source", "image_url", "thoughtSignature", "signature"]
        return d.reduce(0) { $0 + (apart.contains($1.key) ? 0 : size($1.value)) }
    }

    // MARK: cutting

    /// The text, or as much of it as fits, ended at a sentence where one is near and marked as cut.
    static func cut(_ text: String, tokens most: Int = 1_000_000, characters: Int = .max) -> String {
        if text.count <= characters && tokens(text) <= most { return text }
        // The end of an outside block stays, so that what follows is not read as part of it.
        var body = text[...], tail = ""
        // Only in a block the app wrapped itself: outside text may hold the same words.
        if text.hasPrefix("<untrusted source="), let r = text.range(of: "\n</untrusted>", options: .backwards), text[r.lowerBound...].count <= 300 {
            (body, tail) = (text[..<r.lowerBound], String(text[r.lowerBound...]))
        }
        let mark = "\n" + missing
        var room = max(0, most - tokens(tail + mark)) * 3, left = max(0, characters - tail.count - mark.count)
        var end = body.startIndex, taken = 0
        var sentence: (end: String.Index, taken: Int)?, word: (end: String.Index, taken: Int)?
        while end < body.endIndex, left > 0, thirds(body[end]) <= room {
            let c = body[end], next = body.index(after: end)
            room -= thirds(c); left -= 1; taken += 1
            if "。！？\n".contains(c) || (".!?".contains(c) && (next == body.endIndex || body[next].isWhitespace)) { sentence = (next, taken) }
            if c == " " { word = (end, taken) }
            end = next
        }
        if let s = sentence, s.taken * 2 >= taken { end = s.end } else if let w = word, w.taken * 2 >= taken { end = w.end }
        return String(body[..<end]) + tail + mark
    }

    // MARK: what stays

    static func cost(_ t: Turn) -> Int { tokens(t.u) + tokens(t.a) + 10 }

    /// The exchange, shortened only when it alone is larger than `room`.
    static func fit(_ t: Turn, room: Int) -> Turn {
        guard cost(t) > room else { return t }
        var out = t
        out.u = cut(t.u, tokens: room / 2)
        out.a = cut(t.a, tokens: room - tokens(out.u))
        return out
    }

    /// The newest exchanges that fit, however many that is. The last one always stays.
    static func newest(_ turns: [Turn], room: Int, cost: (Turn) -> Int = cost) -> [Turn] {
        var left = room, out: [Turn] = []
        for t in turns.reversed() {
            left -= cost(t)
            guard left >= 0 || out.isEmpty else { break }
            out.append(t)
        }
        return out.reversed()
    }

    static func summaries(_ text: String, room: Int) -> String {
        tokens(text) <= room ? text : room < 100 ? "" : cut(text, tokens: room)
    }

    /// All memories when they fit; otherwise those that fit the question best, newer before older, in their own order.
    static func memories(_ facts: [String], for question: String, room: Int) -> String {
        if facts.isEmpty { return "" }
        let all = facts.map { "- " + $0 }
        let whole = all.joined(separator: "\n")
        if tokens(whole) <= room { return whole }
        let score = facts.map { TextTools.overlap(question, $0) }
        var left = room - tokens(memoriesLeftOut), keep: Set<Int> = []
        for i in all.indices.sorted(by: { (score[$0], $0) > (score[$1], $1) }) {
            let n = tokens(all[i]) + 1
            if n <= left { keep.insert(i); left -= n }
        }
        return (keep.sorted().map { all[$0] } + [memoriesLeftOut]).joined(separator: "\n")
    }

    /// A message with every tool result in it cut to `most`; everything else as it was.
    static func shortened(_ message: [String: Any], tokens most: Int) -> [String: Any] {
        var m = message
        if m["role"] as? String == "tool", let out = m["content"] as? String { m["content"] = cut(out, tokens: most) }
        if let blocks = m["content"] as? [[String: Any]] {
            m["content"] = blocks.map { b -> [String: Any] in
                var b = b
                if b["type"] as? String == "tool_result", let out = b["content"] as? String { b["content"] = cut(out, tokens: most) }
                return b
            }
        }
        if let parts = m["parts"] as? [[String: Any]] {
            m["parts"] = parts.map { p -> [String: Any] in
                var p = p
                if var fr = p["functionResponse"] as? [String: Any], let out = (fr["response"] as? [String: Any])?["result"] as? String {
                    fr["response"] = ["result": cut(out, tokens: most)]
                    p["functionResponse"] = fr
                }
                return p
            }
        }
        return m
    }

    /// Whether a service refused a request for its size. `text`: the error body, in small letters.
    static func tooLong(_ status: Int, _ text: String) -> Bool {
        status == 413 || (status == 400 && ["context_length_exceeded", "maximum context length", "context length exceeded", "context window", "context size", "exceed_context_size",
                                            "prompt is too long", "request_too_large", "request too large", "input token count", "too many tokens"]
            .contains { text.contains($0) })
    }
}
