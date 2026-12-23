import Foundation

/// What a sentence asks for, as far as the iPhone can do it with no AI. Anything not wholly understood is `unknown`.
enum OfflineIntent: Equatable {
    /// One of Tools.specs, run through Tools.run like the AI's own calls.
    case tool(String, [String: String])
    case contact(Reach, name: String, body: String)
    case agenda(tomorrow: Bool)
    case leave(for: String?, by: LeaveTime.Way, remind: Bool)
    case evening
    case reminders(all: Bool)
    case cancelTimer(label: String?, all: Bool)
    case alarms(tomorrow: Bool)
    case cancelAlarm(label: String?, time: String?, all: Bool)
    case timeLeft, battery, memories, repeatLast, coin, listKept
    case dice(count: Int, sides: Int)
    /// Worked out here: nothing of the owner's is read and nothing changes.
    case say(String)
    /// Something is missing; `stem` plus the next words may make the whole sentence.
    case ask(String, stem: String)
    /// "Don't …"
    case nothing
    case two
    case unknown

    enum Reach: String, Equatable { case call, facetime, text }
}

/// The pure part: words in, intent out. Only whole, clear English sentences match.
enum OfflineParser {
    static let help = "On my own I can set timers, alarms and reminders, read your day, call or text, work out sums and units, and toss a coin, master."

    static func parse(_ words: String, now: Date = Date(), calendar: Calendar = .current, names: [String] = ["alfred", "jarvis", "ultron"]) -> OfflineIntent {
        let p = Parse(now: now, calendar: calendar)
        var head = lead(words, names)
        // "Never mind, …" drops what was before, and "don't forget to remind me" asks for it: neither forbids.
        for opening in ["^never ?mind\\b[,.]? *", "^(?:don'?t|do not|never) forget to (?=(?:remind|set|add|make|create|wake|start)\\b)"] {
            head = lead(RX.replace(opening, head, with: ""), names)
        }
        if head.isEmpty { return .unknown }
        if matches("(?:don'?t|do not|never|no need to|i don'?t (?:want|need)) (?!(?:let me )?forget\\b).*", head) != nil { return .nothing }
        let one = p.single(head)
        for separator in [" and then ", " then ", " and also ", " and ", ", ", ". ", "; "] {
            var from = head.startIndex
            while let r = head.range(of: separator, options: .caseInsensitive, range: from..<head.endIndex) {
                let first = p.single(String(head[..<r.lowerBound])), second = p.single(lead(String(head[r.upperBound...]), names))
                if first != .unknown && second != .unknown { return .two }
                from = r.upperBound
            }
        }
        return one
    }

    /// Without the wake word, politeness in front, and closing punctuation.
    static func lead(_ words: String, _ names: [String]) -> String {
        var t = words.replacingOccurrences(of: "\u{2019}", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let last = t.last, ".?!,".contains(last) { t.removeLast() }
        let name = names.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let filler = "^(?:hey|ok|okay|please|can you|could you|would you|will you|now\(name.isEmpty ? "" : "|" + name))\\b[,!]? *"
        while let r = t.range(of: filler, options: [.regularExpression, .caseInsensitive]) { t.removeSubrange(r) }
        return t
    }

    /// The captures of `pattern` over the whole of `text`, or nil.
    static func matches(_ pattern: String, _ text: String) -> [String]? {
        RX.first("^(?:\(pattern))$", text)
    }

    static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    static let day = "(?:today|tonight|tomorrow|(?:on |next )?(?:\(weekdays.joined(separator: "|"))))"

    /// A day on its own, as the reply to "When?".
    static func isDay(_ words: String) -> Bool {
        matches("(?:\(day)|next week)(?: (?:morning|afternoon|evening|night))?", lead(words, [])) != nil
    }

    /// The minutes after midnight that a time can mean: "7" is 7:00 or 19:00. nil unless the whole phrase is a time of day.
    static func clockTimes(_ phrase: String) -> Set<Int>? {
        let t = lead(phrase, []).lowercased()
        // A day would be dropped unseen, and another day's could go: `moment` reads those.
        if matches(".*\\b\(day)\\b.*", t) != nil { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        // Just before midnight and just before noon: the next such time from each gives both readings.
        let times = [-1.0, 43_199].compactMap { from -> Int? in
            let p = Parse(now: Date(timeIntervalSince1970: 864_000 + from), calendar: utc)
            return p.when("at " + RX.replace("^at ", t, with: "")).map { utc.component(.hour, from: $0) * 60 + utc.component(.minute, from: $0) }
        }
        return times.isEmpty ? nil : Set(times)
    }

    /// Which rings a phrase means: "7" (in either half of the day), "tomorrow", "7 tomorrow", "Friday morning", or a local
    /// ISO date-time. nil unless the whole phrase is one. Two Fridays both fit, so he asks which.
    static func moment(_ phrase: String, now: Date = Date(), calendar: Calendar = .current) -> ((Date) -> Bool)? {
        let t = lead(phrase, []).lowercased()
        if let m = matches("(\\d{4})-(\\d\\d)-(\\d\\d)[t ](\\d\\d):(\\d\\d)(?::\\d\\d)?", t) {
            let parts = DateComponents(year: Int(m[1]), month: Int(m[2]), day: Int(m[3]), hour: Int(m[4]), minute: Int(m[5]))
            guard parts.isValidDate(in: calendar), let meant = calendar.date(from: parts) else { return nil }
            return { calendar.isDate($0, equalTo: meant, toGranularity: .minute) }
        }
        let part = "(?: (?:in the )?(morning|afternoon|evening|night))?"
        guard let m = matches("(?:at )?(.*?) ?\\b(\(day))(?:'s)?\(part)(?:,? (?:at )?(.+))?", t) else {
            return clockTimes(t).map { times in { times.contains(calendar.component(.hour, from: $0) * 60 + calendar.component(.minute, from: $0)) } }
        }
        let clock = [m[1], m[4]].filter { !$0.isEmpty }
        let times = clock.first.flatMap(clockTimes)
        guard clock.count < 2, clock.isEmpty || times != nil else { return nil }
        let named = m[2], half = named == "tonight" ? "night" : m[3]
        return { ring in
            let hour = calendar.component(.hour, from: ring)
            if let times, !times.contains(hour * 60 + calendar.component(.minute, from: ring)) { return false }
            if half == "morning" && hour >= 12 || half == "afternoon" && !(12..<18).contains(hour) || (half == "evening" || half == "night") && hour < 17 { return false }
            if let weekday = weekdays.firstIndex(where: named.hasSuffix) { return calendar.component(.weekday, from: ring) == weekday + 1 }
            let ahead = named == "tomorrow" ? 1 : 0
            return calendar.date(byAdding: .day, value: ahead, to: now).map { calendar.isDate(ring, inSameDayAs: $0) } ?? false
        }
    }

    // MARK: numbers
    private static let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
                               "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    /// Number words up to a hundred written as digits.
    static func digits(_ text: String) -> String {
        var t = RX.replace("\\b(?:a|one) hundred\\b", text.lowercased(), with: "100")
        let small = ones.dropFirst().prefix(9).joined(separator: "|")
        for (i, ten) in tens.enumerated() {
            let value = (i + 2) * 10
            for (j, one) in ones.enumerated() where (1...9).contains(j) && t.contains(ten) {
                t = RX.replace("\\b\(ten)[ -]\(one)\\b", t, with: "\(value + j)")
            }
            t = RX.replace("\\b\(ten)\\b(?![ -](?:\(small))\\b)", t, with: "\(value)")
        }
        for (i, one) in ones.enumerated() { t = RX.replace("\\b\(one)\\b", t, with: "\(i)") }
        return t
    }

    /// "10 minutes", "half an hour", "an hour and a half": the length in seconds.
    static func seconds(_ phrase: String) -> Int? {
        var t = digits(phrase).replacingOccurrences(of: "-", with: " ")
        t = RX.replace("\\b(?:a )?quarter of an hour\\b", t, with: "15 minutes")
        t = RX.replace("\\bhalf an? (hour|minute)\\b", t, with: "0.5 $1")
        t = RX.replace("\\b(\\d+) and a half (hour|minute)s?\\b", t, with: "$1.5 $2")
        t = RX.replace("\\ban? (hour|minute|second|day) and a half\\b", t, with: "1.5 $1")
        t = RX.replace("\\b(\\d+) (hour|minute)s? and a half\\b", t, with: "$1.5 $2")
        t = RX.replace("\\ban? (hour|minute|second|day)\\b", t, with: "1 $1")
        let part = "(\\d{1,5}(?:\\.\\d)?) ?(days?|hours?|hrs?|minutes?|mins?|seconds?|secs?)"
        guard matches("\(part)(?:(?:,| and|, and)? \(part))*", t) != nil else { return nil }
        let total = RX.all(part, t).reduce(0.0) { sum, m in
            let unit: Double = m[2].hasPrefix("d") ? 86_400 : m[2].hasPrefix("h") ? 3_600 : m[2].hasPrefix("m") ? 60 : 1
            return sum + (Double(m[1]) ?? 0) * unit
        }
        return total > 0 && total < 40_000_000 ? Int(total.rounded()) : nil
    }
}

/// One reading of one sentence, at one moment.
private struct Parse {
    let now: Date
    let calendar: Calendar

    private func match(_ pattern: String, _ text: String) -> [String]? { OfflineParser.matches(pattern, text) }

    func single(_ head: String) -> OfflineIntent {
        // What the owner dictates keeps its last words; everything else drops the courtesies.
        if let m = match("remember (?:that )?(.+)", head), match("(?:to|when|me|the time)\\b.*", m[1]) == nil {
            if ["that", "this", "it"].contains(m[1].lowercased()) { return .ask("Remember what, master?", stem: "remember that") }
            return .tool("remember", ["fact": m[1]])
        }
        if let m = match("(?:text|message|send (?:a )?(?:text|message) to) (.+?)(?:,? (?:saying|that says|to say)\\b|:) *(.*)", head), let name = person(m[1]) {
            return m[2].isEmpty ? .ask("What shall it say, master?", stem: "text \(name) saying") : .contact(.text, name: name, body: m[2])
        }
        let t = RX.replace("(?:,? (?:please|master|alfred|jarvis|for me|thanks|thank you|right now|now))+$", head, with: "")
        return leave(t) ?? evening(t) ?? timer(t) ?? alarm(t) ?? reminder(t) ?? phone(t) ?? diary(t) ?? phoneItself(t) ?? clockAndDates(t) ?? chance(t)
            ?? Sums.answer(t).map(OfflineIntent.say) ?? .unknown
    }

    // MARK: timers
    private func timer(_ t: String) -> OfflineIntent? {
        if match("(?:set|start)(?: me)?(?: a| another)? timer(?: for)?", t) != nil || match("timer", t) != nil {
            return .ask("For how long, master?", stem: "set a timer for")
        }
        var length: String?, label = ""
        if let m = match("(?:(?:set|start)(?: me)?(?: a| another)? )?timer (?:for |of )?(.+?)(?: (?:for|called|named) (?:the )?(.+))?", t) {
            (length, label) = (m[1], m[2])
        } else if let m = match("(?:(?:set|start)(?: me)? )?(?:a |an |another )?(.+?) timer(?: (?:for|called|named) (?:the )?(.+))?", t),
                  OfflineParser.seconds(m[1]) != nil || OfflineParser.seconds(plural(m[1])) != nil {
            (length, label) = (OfflineParser.seconds(m[1]) != nil ? m[1] : plural(m[1]), m[2])
        }
        if let length, match("\\d{1,5}", OfflineParser.digits(length)) != nil {
            return .ask("Minutes or hours, master?", stem: "set a timer for \(length)")
        }
        if let length, let s = OfflineParser.seconds(length) {
            guard s % 60 == 0, s <= 604_800 else { return .say("On my own I time in whole minutes, up to a week, master.") }
            return .tool("set_timer", label.isEmpty ? ["minutes": "\(s / 60)"] : ["minutes": "\(s / 60)", "label": label])
        }
        if let m = match("(?:cancel|stop|delete|remove|clear|end|turn off) (?:(all|every(?: single)?)(?: of)? )?(?:(?:the|my) )?(?:(.+?) )?timers?", t) {
            let name = m[2].lowercased()
            return .cancelTimer(label: name.isEmpty || name == "all" ? nil : name, all: !m[1].isEmpty || name == "all")
        }
        if match("how (?:long|much time)(?: is)?(?: there)?(?: left| remaining)(?: (?:on|of) (?:the|my)(?: .+)? timers?)?", t) != nil
            || match("(?:check (?:the|my) timers?|how(?:'s| is) (?:the|my) timer(?: doing)?|what timers (?:are running|do i have))", t) != nil {
            return .timeLeft
        }
        return nil
    }

    /// "5 minute" as in "a 5 minute timer".
    private func plural(_ length: String) -> String {
        RX.replace("\\b(hour|minute|second)$", length.replacingOccurrences(of: "-", with: " "), with: "$1s")
    }

    // MARK: alarms and reminders
    private func alarm(_ t: String) -> OfflineIntent? {
        if let m = match("(?:(?:which|what) alarms?(?: (?:are|is))?(?: set| on| do i have(?: set)?| have i (?:got|set))?|do i have (?:an |any )?alarms?(?: set)?|(?:is|are) (?:there )?(?:an |any |my )?alarms? set"
                         + "|when (?:does my (?:next )?alarm go off|is my (?:next )?alarm(?: set for)?|will my alarm go off)|what time (?:is my (?:next )?alarm(?: set(?: for)?)?|does my alarm go off)"
                         + "|(?:list|read|tell|show|check)(?: me)?(?: my)?(?: active)? alarms)(?: (?:for )?(tomorrow))?", t) {
            return .alarms(tomorrow: !m[1].isEmpty)
        }
        if let m = match("(?:cancel|stop|delete|remove|clear(?: out)?|end|turn off|switch off) (?:(all|every(?: single)?)(?: of)? )?(?:(?:the|my|that) )?(?:(.+?) )?alarms?(?: (at|for|on|called|named) (?:the )?(.+)| (\(OfflineParser.day).*))?", t) {
            var name = m[2].lowercased(), time: String?
            let all = !m[1].isEmpty || name == "all"
            if name == "all" { name = "" }
            if OfflineParser.moment(name) != nil { (time, name) = (name, "") }
            else if let own = match("(\(OfflineParser.day)(?: (?:morning|afternoon|evening|night))?)'s (.+)", name) { (time, name) = (own[1], own[2]) }
            let after = m[4].lowercased() + m[5].lowercased()
            if !after.isEmpty {
                let both = [time, after].compactMap { $0 }.joined(separator: " ")
                if OfflineParser.moment(both) != nil { time = both }
                else if name.isEmpty && ["for", "called", "named"].contains(m[3].lowercased()) { name = after }
                else { return nil }
            }
            return .cancelAlarm(label: name.isEmpty ? nil : name, time: time, all: all)
        }
        if match("(?:set|make)(?: me)?(?: an?)? alarm|wake me(?: up)?", t) != nil {
            return .ask("For what time, master?", stem: "set an alarm for")
        }
        guard let m = match("(?:(?:set|make)(?: me)?(?: an?)? alarm|wake me(?: up)?) (.+)", t) else { return nil }
        var phrase = m[1]
        if let f = match("for (.+)", phrase) { phrase = f[1] }
        // "for 7" and "at 7" mean the same here.
        if match(OfflineParser.day, phrase) != nil { return .ask("For what time, master?", stem: "set an alarm for \(phrase)") }
        if match("(?:at|in|today|tomorrow|tonight|on)\\b.*", phrase) == nil { phrase = "at " + phrase }
        guard let due = when(phrase) else { return nil }
        return .tool("set_alarm", ["time": stamp(due)])
    }

    private func reminder(_ t: String) -> OfflineIntent? {
        guard let m = match("(?:remind me|(?:set|add|make|create)(?: me)? a reminder|don'?t let me forget)(?: (.+))?", t) else { return nil }
        let rest = m[1]
        let words = rest.split(separator: " ").map(String.init)
        var due: Date?, about = rest, time = ""
        // The longest stretch at either end that is wholly a time.
        for i in words.indices where due == nil {
            let tail = words[i...].joined(separator: " ")
            if let d = when(tail) { (due, about, time) = (d, words[..<i].joined(separator: " "), tail) }
        }
        for i in words.indices.reversed() where due == nil {
            let front = words[...i].joined(separator: " ")
            if let d = when(front) { (due, about, time) = (d, words[(i + 1)...].joined(separator: " "), front) }
        }
        let task = { (s: String) in RX.replace("^(?:(?:to|about|that|of|for)\\b *)+", s, with: "") }
        about = task(about)
        if due != nil {
            // A day said apart from the clock time belongs to it.
            let day = "\(OfflineParser.day)(?: (?:morning|afternoon|evening|night))?"
            var apart = ""
            if let g = match("(\(day))(?: (.*))?", about) { (apart, about) = (g[1], task(g[2])) }
            else if let g = match("(?:(.*) )?(\(day))", about) { (apart, about) = (g[2], g[1]) }
            if !apart.isEmpty {
                due = when("\(time) \(apart)")
                if due == nil { return .ask("When shall I remind you, master?", stem: "remind me to \(about)") }
            }
        }
        if ["", "at", "it", "this", "that", "something"].contains(about.lowercased()) {
            return .ask("Remind you of what, master?", stem: due == nil ? "remind me to" : "remind me \(rest)")
        }
        guard let due else { return .ask("When shall I remind you, master?", stem: "remind me \(rest)") }
        // A date still in the words is one he hasn't understood: better no reminder than the wrong day.
        if RX.first(Self.otherDate, OfflineParser.digits(about)) != nil {
            return .say("I can't place that date on my own, master. Say today, tomorrow or a weekday, with the time.")
        }
        return .tool("create_reminder", ["title": about, "due": stamp(due)])
    }

    private static var otherDate: String {
        let month = "(?:\(months.joined(separator: "|")))"
        let nth = "(?:\\d{1,2}(?:st|nd|rd|th)?|first|second|third|(?:four|fif|six|seven|eigh|nin|ten|eleven|twelf)th)"
        let words = ["today", "tonight", "tomorrow", "day after", "(?:next|this) (?:week|weekend|month|year|morning|afternoon|evening)",
                     "in \\d+ (?:days?|weeks?|months?|years?)", "on the \(nth)", "\(month) (?:the )?\(nth)", "\(nth) (?:of )?\(month)"]
        return "\\b(?:\((words + OfflineParser.weekdays).joined(separator: "|")))\\b"
    }

    /// Always a Gregorian year, as Tools.parseWhen reads it, whatever calendar the iPhone shows.
    private func stamp(_ d: Date) -> String {
        let f = formatter("yyyy-MM-dd'T'HH:mm")
        f.calendar = Calendar(identifier: .gregorian); f.timeZone = calendar.timeZone
        return f.string(from: d)
    }

    private func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = calendar; f.timeZone = calendar.timeZone
        f.dateFormat = format
        return f
    }

    /// A moment still to come, or nil unless the whole phrase names one. With morning or afternoon unsaid,
    /// it is the next such hour; on a later day, the first.
    func when(_ phrase: String) -> Date? {
        var t = OfflineParser.digits(phrase)
        t = RX.replace("\\b([ap])\\.m\\b\\.?", t, with: "$1m")
        if let m = match("in (.+?)(?:'? time)?", t) { return OfflineParser.seconds(m[1]).map { now.addingTimeInterval(Double($0)) } }
        let day = "(today|tonight|tomorrow|(?:on |next )?(?:\(OfflineParser.weekdays.joined(separator: "|"))))"
        let part = "(morning|afternoon|evening|night)"
        let clock = "((?:half|quarter|\\d{1,2}(?: minutes?)?) (?:past|to|after) \\d{1,2}|noon|midday|midnight|\\d{1,2}(?:[:. ]\\d{2})?)(?: o'?clock)?(?: ?(am|pm))?"
        guard let m = match("(?:\(day) ?)?(?:\(part) ?)?(?:at (?:a )?\(clock))(?: ?\(day))?(?: (?:in the |at )?\(part))?", t) else { return nil }
        let dayWord = (m[1].isEmpty ? m[5] : m[1]).split(separator: " ").last.map(String.init) ?? ""
        let partWord = m[2].isEmpty ? m[6] : m[2]
        if !m[1].isEmpty && !m[5].isEmpty { return nil }
        var hour = 0, minute = 0, exact = !m[4].isEmpty
        let time = m[3]
        if time == "noon" || time == "midday" { (hour, exact) = (12, true) }
        else if time == "midnight" { (hour, exact) = (0, true) }
        else if let r = match("(half|quarter|\\d{1,2})(?: minutes?)? (past|to|after) (\\d{1,2})", time) {
            let amount = r[1] == "half" ? 30 : r[1] == "quarter" ? 15 : Int(r[1]) ?? 60
            hour = Int(r[3]) ?? 99
            guard amount < 60, (1...12).contains(hour), !(r[2] == "to" && r[1] == "half") else { return nil }
            if r[2] == "to" { (hour, minute) = (hour == 1 ? 12 : hour - 1, 60 - amount) } else { minute = amount }
        } else {
            let numbers = time.split { !$0.isNumber }.compactMap { Int($0) }
            hour = numbers.first ?? 99
            minute = numbers.count > 1 ? numbers[1] : 0
            if hour > 12 || hour == 0 || time.hasPrefix("0") { exact = true }
        }
        guard hour < 24, minute < 60 else { return nil }
        let meridiem = !m[4].isEmpty ? m[4] : partWord == "morning" ? "am" : !partWord.isEmpty || dayWord == "tonight" ? "pm" : ""
        if !meridiem.isEmpty && time != "noon" && time != "midnight" && time != "midday" {
            guard hour <= 12 || (meridiem == "pm" && m[4].isEmpty) else { return nil }
            // Twelve at night is the next day's first hour, which "tonight" leaves in doubt.
            if hour == 12 && m[4].isEmpty && meridiem == "pm" && partWord != "afternoon" { return nil }
            if meridiem == "pm" && hour < 12 { hour += 12 }
            if meridiem == "am" && hour == 12 { hour = 0 }
            exact = true
        }
        let hours = exact ? [hour] : [hour % 12, hour % 12 + 12]
        let today = calendar.startOfDay(for: now)
        func at(_ offset: Int, _ h: Int) -> Date? {
            calendar.date(byAdding: .day, value: offset, to: today).flatMap { calendar.date(bySettingHour: h, minute: minute, second: 0, of: $0) }
        }
        func coming(_ offsets: [Int]) -> Date? {
            offsets.flatMap { o in hours.compactMap { at(o, $0) } }.first { $0 > now }
        }
        switch dayWord {
        case "": return coming([0, 1])
        case "today", "tonight": return coming([0])
        case "tomorrow": return coming([1])
        default:
            guard let wanted = OfflineParser.weekdays.firstIndex(of: dayWord) else { return nil }
            let ahead = (wanted + 1 - calendar.component(.weekday, from: now) + 7) % 7
            return coming([ahead, ahead + 7])
        }
    }

    // MARK: calls and texts
    private func person(_ raw: String) -> String? {
        let words = raw.lowercased().split(separator: " ")
        let not: Set<String> = ["me", "a", "an", "the", "it", "this", "that", "them", "and", "or", "at", "on", "in", "off", "back", "again",
                                "i", "i'm", "you", "to", "for", "later", "tomorrow", "tonight", "today"]
        guard (1...3).contains(words.count), words.allSatisfy({ !not.contains(String($0)) }) else { return nil }
        // "Call my mum" means the contact "Mum".
        let name = RX.replace("^my\\b *", raw, with: "")
        return name.isEmpty ? nil : name
    }

    private func phone(_ t: String) -> OfflineIntent? {
        if match("(?:call|phone|ring|facetime)(?: someone| somebody)?", t) != nil { return .ask("Whom shall I call, master?", stem: "call") }
        if match("(?:text|message|send (?:a )?(?:text|message))(?: someone| somebody)?", t) != nil { return .ask("Whom shall I text, master?", stem: "text") }
        if let m = match("(call|phone|ring|facetime) (.+)", t) {
            let way: OfflineIntent.Reach = m[1].lowercased() == "facetime" ? .facetime : .call
            if match("\\+?[\\d ()-]{3,}", m[2]) != nil { return .contact(way, name: m[2], body: "") }
            return person(m[2]).map { .contact(way, name: $0, body: "") }
        }
        // Without "saying" only a short name is safe: the rest could be the message.
        if let m = match("(?:text|message|send (?:a )?(?:text|message) to) (.+)", t), let name = person(m[1]), name.split(separator: " ").count <= 2 {
            return .ask("What shall it say, master?", stem: "text \(name) saying")
        }
        return nil
    }

    // MARK: the owner's day and memory
    private func leave(_ t: String) -> OfflineIntent? {
        let go = "(?:leave|set off|head (?:out|off))(?: (?:for|to get to) (?:my |the |our )?(.+?))?(?: (by car|on foot|walking|by (?:public transport|train|bus)))?"
        let ask = match("(?:when|what time) (?:do i (?:have|need) to|should i|must i) \(go)", t)
        let remind = match("(?:(?:remind|tell|warn|alert) me|let me know) when (?:i (?:have|need) to|i should|i must|it(?:'s| is) time to) \(go)", t)
        guard let m = ask ?? remind, !OfflineParser.isDay(m[1]) else { return nil }
        let way = m[2].lowercased()
        return .leave(for: m[1].isEmpty ? nil : m[1], by: way.isEmpty || way == "by car" ? .car : way.hasPrefix("by") ? .transit : .foot, remind: ask == nil)
    }
    private func evening(_ t: String) -> OfflineIntent? {
        match("(?:(?:give me|read(?: me)?|tell me|show me|let me have) )?(?:my |the |an )?evening report|sum up my day|what (?:did you do|have you done)(?: for me)? today", t) == nil ? nil : .evening
    }
    private func diary(_ t: String) -> OfflineIntent? {
        let whats = "(?:what(?:'s| is| do i have)|read(?: me)?|tell me|show me)"
        if let m = match("(?:\(whats) )?(?:on )?(?:my |the )?(?:agenda|calendar|diary|schedule)(?: (?:for|look like))?(?: (today|tomorrow))?", t) {
            return .agenda(tomorrow: m[1].lowercased() == "tomorrow")
        }
        if let m = match("(?:what(?:'s| is) on|what do i have on|do i have anything(?: on)?|what(?:'s| is) happening) (today|tomorrow)", t) {
            return .agenda(tomorrow: m[1].lowercased() == "tomorrow")
        }
        if let m = match("(?:what(?:'s| is) )?(today|tomorrow)'s (?:agenda|schedule|calendar)", t) { return .agenda(tomorrow: m[1].lowercased() == "tomorrow") }
        if let m = match("(?:(?:what are|what(?:'s| is) on|read(?: me)?|tell me|show me|list) )?(?:(all)(?: of)? )?my (?:reminders|to-?do list)(?: (?:for )?(today))?", t) {
            return .reminders(all: m[2].isEmpty)
        }
        if match("(?:what do you remember(?: about me)?|what do you know about me|(?:read|show me|tell me) (?:my )?memories)", t) != nil { return .memories }
        if match("(?:what (?:did|have) you (?:keep|kept|save for later)|(?:read|show me|tell me) (?:my |the )?kept questions)", t) != nil { return .listKept }
        return nil
    }

    // MARK: the phone and Alfred himself
    private func phoneItself(_ t: String) -> OfflineIntent? {
        if match("(?:what(?:'s| is) (?:my |the )?battery(?: level| percentage| at)?|how(?:'s| is) (?:my |the )?battery|how much battery(?: do i have)?(?: is)?(?: left)?|battery(?: level| status)?|check (?:my |the )?battery)", t) != nil { return .battery }
        if let m = match("(?:turn|switch) (on|off) (?:the |my )?(?:flashlight|torch)|(?:turn|switch) (?:the |my )?(?:flashlight|torch) (on|off)|(?:flashlight|torch) (on|off)", t) {
            return .tool("flashlight", ["on": (m.dropFirst().first { !$0.isEmpty } ?? "").lowercased() == "on" ? "true" : "false"])
        }
        if let m = match("(?:open|launch|start) (?:up )?(?:the )?(.+?)(?: app)?", t), Tools.appLinks[m[1].lowercased()] != nil {
            return .tool("open_app", ["name": m[1]])
        }
        if match("(?:repeat(?: that)?|say (?:that|it) again|what did you (?:just )?say|pardon)", t) != nil { return .repeatLast }
        if match("(?:help|what can you do(?: (?:offline|without (?:the )?internet))?)", t) != nil { return .say(OfflineParser.help) }
        return nil
    }

    // MARK: clock and calendar
    private func clockAndDates(_ t: String) -> OfflineIntent? {
        let what = "(?:what(?:'s| is)|tell me)"
        if match("(?:what time is it|\(what) the time|what(?:'s| is) the current time|do you have the time)", t) != nil {
            return .say("It's \(formatter("h:mm a").string(from: now)), master.")
        }
        if match("(?:\(what) (?:the date|today's date)(?: today)?|what day is (?:it|today)(?: today)?|what date is it(?: today)?)", t) != nil {
            return .say("It's \(formatter("EEEE, MMMM d, yyyy").string(from: now)), master.")
        }
        let lower = OfflineParser.digits(t)
        if let m = match("what day(?: of the week)? (is|was|will) (?:it (?:on )?)?(?:the )?(.+?)(?: be)?", lower), let d = date(m[2], next: true, last: m[1] == "was") {
            guard let d = d.date else { return .say("There is no such date, master.") }
            return .say("\(formatter("MMMM d, yyyy").string(from: d)) \(d < calendar.startOfDay(for: now) ? "was" : "is") a \(formatter("EEEE").string(from: d)), master.")
        }
        if let m = match("how many (?:days|sleeps) (?:(?:are )?(?:there )?(?:left )?(?:until|till|til|to|before)) (.+)", lower), let d = date(m[1], next: true) {
            guard let d = d.date else { return .say("There is no such date, master.") }
            let n = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: d).day ?? 0
            let name = formatter("MMMM d, yyyy").string(from: d)
            if n < 0 { return .say("\(name) has already passed, master.") }
            return .say(n == 0 ? "\(name) is today, master." : "\(n) day\(n == 1 ? "" : "s") until \(name), master.")
        }
        return nil
    }

    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let named = ["christmas": (12, 25), "christmas day": (12, 25), "christmas eve": (12, 24), "new year": (1, 1),
                                "new year's day": (1, 1), "new year's eve": (12, 31), "halloween": (10, 31), "valentine's day": (2, 14)]

    private struct Named { let date: Date? }

    /// nil when this is no date at all; a nil `date` when it names a day that does not exist.
    /// `last`: the latest such day that has been, not the next one.
    private func date(_ phrase: String, next: Bool, last: Bool = false) -> Named? {
        let month = "(\(Self.months.joined(separator: "|")))", day = "(\\d{1,2})(?:st|nd|rd|th)?", year = "(?:,? (\\d{4}))?"
        var m = 0, d = 0, y = 0
        if let n = Self.named[phrase] { (m, d) = n }
        else if let r = match("\(month) (?:the )?\(day)\(year)", phrase) { (m, d, y) = (Self.months.firstIndex(of: r[1].lowercased())! + 1, Int(r[2])!, Int(r[3]) ?? 0) }
        else if let r = match("\(day)(?: of)? \(month)\(year)", phrase) { (d, m, y) = (Int(r[1])!, Self.months.firstIndex(of: r[2].lowercased())! + 1, Int(r[3]) ?? 0) }
        else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        func real(_ year: Int) -> Date? {
            guard let out = gregorian.date(from: DateComponents(year: year, month: m, day: d)),
                  gregorian.component(.month, from: out) == m, gregorian.component(.day, from: out) == d else { return nil }
            return out
        }
        if y != 0 { return Named(date: real(y)) }
        let this = gregorian.component(.year, from: now), today = gregorian.startOfDay(for: now)
        if last { return Named(date: (0...8).lazy.compactMap { real(this - $0) }.first { $0 <= today }) }
        return Named(date: (this...(this + 8)).lazy.compactMap(real).first { !next || $0 >= today })
    }

    // MARK: chance
    private func chance(_ t: String) -> OfflineIntent? {
        if match("(?:(?:flip|toss) a coin|heads or tails)", t) != nil { return .coin }
        let d = OfflineParser.digits(t)
        if match("roll (?:a |the |1 )?(?:die|dice)", d) != nil { return .dice(count: 1, sides: 6) }
        if match("roll 2 dice", d) != nil { return .dice(count: 2, sides: 6) }
        if let m = match("roll (?:a )?(\\d{1,3})[- ]sided (?:die|dice)", d), let n = Int(m[1]), n >= 2 { return .dice(count: 1, sides: n) }
        return nil
    }
}

/// Arithmetic, percentages, tips and units in decimal numbers, so money and measures don't drift.
enum Sums {
    private struct Value { var x: Decimal; var rough = false }
    private enum Fault: Error { case zero, size, grammar }

    static func answer(_ sentence: String) -> String? {
        var t = OfflineParser.digits(sentence)
        t = RX.replace("(\\d),(?=\\d{3}\\b)", t, with: "$1")
        t = RX.replace("(\\d) point (\\d)", t, with: "$1.$2")
        t = RX.replace("%", t, with: " percent")
        t = RX.replace(" +", t, with: " ")
        let asked = RX.replace("^(?:what(?:'s| is)|calculate|work out|how much is|convert|tell me) +", t, with: "")
        do { return try units(asked) ?? percent(asked) ?? arithmetic(asked, bare: asked == t) }
        catch Fault.zero { return "Nothing can be divided by zero, master." }
        catch Fault.size { return "That number is too large for me, master." }
        catch { return nil }
    }

    private static let number = "(-?\\d{1,15}(?:\\.\\d{1,10})?)"

    private static func value(_ s: String) throws -> Value {
        guard let d = Decimal(string: s, locale: Locale(identifier: "en_US_POSIX")) else { throw Fault.grammar }
        return Value(x: d)
    }

    private static func apply(_ a: Value, _ op: Character, _ b: Value) throws -> Value {
        var l = a.x, r = b.x, out = Decimal()
        let error: Decimal.CalculationError
        switch op {
        case "+": error = NSDecimalAdd(&out, &l, &r, .plain)
        case "-": error = NSDecimalSubtract(&out, &l, &r, .plain)
        case "*": error = NSDecimalMultiply(&out, &l, &r, .plain)
        default:
            if r == 0 { throw Fault.zero }
            error = NSDecimalDivide(&out, &l, &r, .plain)
        }
        guard error == .noError || error == .lossOfPrecision, abs(out) < Decimal(sign: .plus, exponent: 24, significand: 1) else { throw Fault.size }
        return Value(x: out, rough: a.rough || b.rough || error == .lossOfPrecision)
    }

    private static func show(_ v: Value) -> String {
        var x = v.x, short = Decimal()
        NSDecimalRound(&short, &x, 6, .plain)
        if short == 0 && v.x != 0 { return "almost nothing" }
        let s = NSDecimalNumber(decimal: short).stringValue
        return short != v.x || v.rough ? "about " + s : s
    }

    private static func said(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() + ", master." }

    private static func arithmetic(_ text: String, bare: Bool) throws -> String? {
        var t = text
        for (words, sign) in [("multiplied by", "*"), ("divided by", "/"), ("times", "*"), ("plus", "+"), ("minus", "-"), ("over", "/"), ("x", "*")] {
            t = RX.replace("(?<=[\\d)d]) ?\\b\(words)\\b ?(?=[\\d(-])", t, with: sign)
        }
        t = t.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
        t = RX.replace("\\bsquared\\b", t, with: "^")
        guard t.count <= 120, RX.first("^[\\d.+*/() ^-]+$", t) != nil, RX.first("[\\d)^] *[+*/^-]|\\^", t) != nil else { return nil }
        // "555-1234" on its own is a number to ring, not a sum.
        if bare && RX.first("^[\\d() -]+$", t) != nil && !t.contains(" - ") { return nil }
        var tokens: [String] = []
        for m in RX.all("\\d+(?:\\.\\d+)?|[^ ]", t) { tokens.append(m[0]) }
        var at = 0, depth = 0
        func peek() -> String { at < tokens.count ? tokens[at] : "" }
        func factor() throws -> Value {
            depth += 1
            defer { depth -= 1 }
            guard depth < 20, at < tokens.count else { throw Fault.grammar }
            let token = tokens[at]
            at += 1
            var v: Value
            if token == "-" { return try apply(Value(x: 0), "-", factor()) }
            if token == "(" {
                v = try sum()
                guard peek() == ")" else { throw Fault.grammar }
                at += 1
            } else {
                guard token.count <= 20 else { throw Fault.size }
                v = try value(token)
            }
            while peek() == "^" { at += 1; v = try apply(v, "*", v) }
            return v
        }
        func term() throws -> Value {
            var v = try factor()
            while ["*", "/"].contains(peek()) { let op = Character(tokens[at]); at += 1; v = try apply(v, op, factor()) }
            return v
        }
        func sum() throws -> Value {
            var v = try term()
            while ["+", "-"].contains(peek()) { let op = Character(tokens[at]); at += 1; v = try apply(v, op, term()) }
            return v
        }
        let v = try sum()
        guard at == tokens.count else { return nil }
        return said("that's \(show(v))")
    }

    private static func percent(_ t: String) throws -> String? {
        func m(_ pattern: String) -> [String]? { OfflineParser.matches(pattern, t) }
        let n = number, money = "[£$€]?"
        let hundred = Value(x: 100)
        func part(_ rate: String, of whole: String) throws -> Value {
            try apply(apply(value(whole), "*", value(rate)), "/", hundred)
        }
        if let g = m("\(n) percent of \(money)\(n)") { return said("that's \(show(try part(g[1], of: g[2])))") }
        if let g = m("what percent(?:age)? of \(money)\(n) is \(money)\(n)") {
            return said("that's \(show(try apply(apply(value(g[2]), "*", hundred), "/", value(g[1])))) percent")
        }
        if let g = m("\(money)\(n) is what percent(?:age)? of \(money)\(n)") {
            return said("that's \(show(try apply(apply(value(g[1]), "*", hundred), "/", value(g[2])))) percent")
        }
        if let g = m("\(n) percent off \(money)\(n)") { return said("that leaves \(show(try apply(value(g[2]), "-", part(g[1], of: g[2]))))") }
        if let g = m("add \(n) percent to \(money)\(n)") { return said("that makes \(show(try apply(value(g[2]), "+", part(g[1], of: g[2]))))") }
        var rate = "", bill = ""
        if let g = m("(?:(?:a|the) )?\(n) percent tip (?:on|for) \(money)\(n)(?: (?:dollars|pounds|euros))?") { (rate, bill) = (g[1], g[2]) }
        else if let g = m("(?:(?:a|the) )?tip (?:on|for) \(money)\(n)(?: (?:dollars|pounds|euros))? at \(n) percent") { (bill, rate) = (g[1], g[2]) }
        else { return nil }
        let tip = try part(rate, of: bill)
        return said("the tip is \(show(tip)), so \(show(try apply(value(bill), "+", tip))) altogether")
    }

    /// Kind, size in the kind's base unit, plural name. Temperatures convert by formula.
    private static let units: [(names: String, kind: String, size: String, plural: String)] = [
        ("mm|millimet(?:er|re)s?", "length", "0.001", "millimetres"), ("cm|centimet(?:er|re)s?", "length", "0.01", "centimetres"),
        ("m|met(?:er|re)s?", "length", "1", "metres"), ("km|kms|kilomet(?:er|re)s?", "length", "1000", "kilometres"),
        ("inch(?:es)?", "length", "0.0254", "inches"), ("ft|foot|feet", "length", "0.3048", "feet"), ("yards?", "length", "0.9144", "yards"),
        ("miles?", "length", "1609.344", "miles"),
        ("mg|milligram(?:me)?s?", "weight", "0.001", "milligrams"), ("g|gram(?:me)?s?", "weight", "1", "grams"),
        ("kg|kgs|kilos?|kilogram(?:me)?s?", "weight", "1000", "kilograms"), ("tonnes?", "weight", "1000000", "tonnes"),
        ("oz|ounces?", "weight", "28.349523125", "ounces"), ("lb|lbs|pounds?", "weight", "453.59237", "pounds"), ("stones?", "weight", "6350.29318", "stone"),
        ("ml|millilit(?:er|re)s?", "volume", "1", "millilitres"), ("l|lit(?:er|re)s?", "volume", "1000", "litres"),
        ("tsp|teaspoons?", "volume", "4.92892159375", "US teaspoons"), ("tbsp|tablespoons?", "volume", "14.78676478125", "US tablespoons"),
        ("fl oz|fluid ounces?", "volume", "29.5735295625", "US fluid ounces"), ("cups?", "volume", "236.5882365", "US cups"),
        ("pints?", "volume", "473.176473", "US pints"), ("quarts?", "volume", "946.352946", "US quarts"), ("gallons?", "volume", "3785.411784", "US gallons"),
        ("mph|miles (?:per|an) hour", "speed", "1609.344", "miles per hour"), ("km/h|kph|kmh|kilomet(?:er|re)s (?:per|an) hour", "speed", "1000", "kilometres per hour"),
        ("m/s|met(?:er|re)s (?:per|a) second", "speed", "3600", "metres per second"), ("knots?", "speed", "1852", "knots"),
        ("c|celsius|centigrade|degrees? (?:c|celsius|centigrade)", "heat", "c", "degrees Celsius"),
        ("f|fahrenheit|degrees? (?:f|fahrenheit)", "heat", "f", "degrees Fahrenheit"), ("kelvins?", "heat", "k", "kelvin")
    ]

    private static func units(_ t: String) throws -> String? {
        let unit = "(\(units.map(\.names).joined(separator: "|")))"
        var amount = "", from = "", to = ""
        if let g = OfflineParser.matches("\(number) ?\(unit) (?:to|in|into|as) \(unit)", t) { (amount, from, to) = (g[1], g[2], g[3]) }
        else if let g = OfflineParser.matches("how many \(unit) (?:are |is )?(?:there )?(?:in )?(\(number)|a|an) ?\(unit)", t) {
            (to, amount, from) = (g[1], ["a", "an"].contains(g[2].lowercased()) ? "1" : g[2], g[4])
        } else { return nil }
        func find(_ s: String) -> (names: String, kind: String, size: String, plural: String)? {
            units.first { OfflineParser.matches($0.names, s) != nil }
        }
        guard let a = find(from), let b = find(to) else { return nil }
        guard a.kind == b.kind else { return "I can't turn \(a.plural) into \(b.plural), master." }
        var v = try value(amount)
        if a.kind == "heat" {
            let five = Value(x: 5), nine = Value(x: 9), freeze = Value(x: 32), zero = try value("273.15")
            if a.size == "f" { v = try apply(apply(apply(v, "-", freeze), "*", five), "/", nine) }
            if a.size == "k" { v = try apply(v, "-", zero) }
            if b.size == "f" { v = try apply(apply(apply(v, "*", nine), "/", five), "+", freeze) }
            if b.size == "k" { v = try apply(v, "+", zero) }
        } else {
            v = try apply(apply(v, "*", value(a.size)), "/", value(b.size))
        }
        // "Feet", "inches"; "stone" and "kelvin" stay as they are.
        let one = b.plural == "feet" ? "foot" : b.plural == "inches" ? "inch" : RX.replace("^((?:US (?:fluid )?)?\\w+?)s\\b", b.plural, with: "$1")
        return said("that's \(show(v)) \(show(v) == "1" ? one : b.plural)")
    }
}
