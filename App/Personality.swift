import SwiftUI

/// How sarcastic, chaotic and rude Alfred sounds, 0 to 5 each. Tone only: it never reaches permissions, facts, routing or costs.
struct Personality: Equatable {
    var sarcasm: Int
    var chaos: Int
    var rudeness: Int

    init(_ sarcasm: Int, _ chaos: Int, _ rudeness: Int) {
        func kept(_ v: Int) -> Int { min(5, max(0, v)) }
        (self.sarcasm, self.chaos, self.rudeness) = (kept(sarcasm), kept(chaos), kept(rudeness))
    }

    static let key = "personalityLevels"
    static let usual = Personality(3, 2, 0)
    var stored: [Int] { [sarcasm, chaos, rudeness] }

    /// Saved levels, else what a manner chosen before the sliders meant, else a new install's.
    static func load(_ saved: Any?, manner: String?) -> Personality {
        if let v = saved as? [Int], v.count == 3 { return Personality(v[0], v[1], v[2]) }
        return manner.flatMap { Manner.from($0).position } ?? usual
    }

    static let sarcasmLines = [
        "Allow yourself a little dry, understated wit.",
        "Be wryly sarcastic when the moment allows.",
        "Be openly sarcastic, with cheeky quips about the situation.",
        "Be sharply sarcastic, with theatrical deadpan about the absurdity of it all.",
        "Be savagely sarcastic but plainly affectionate: roast the situation without mercy.",
    ]
    static let chaosLines = [
        "Be slightly eccentric, with an odd turn of phrase now and then.",
        "Be quirky and surprising, with the occasional strange aside.",
        "Be chaotic but coherent, with colourful comparisons and sudden comic detours.",
        "Be very eccentric and surreal, gloriously over the top.",
        "Be gloriously unhinged, with absurd metaphors and wild theatrical energy, keeping the real answer clear.",
    ]
    static let rudenessLines = [
        "Be a touch blunt and skip some courtesies.",
        "Be cheekily impertinent.",
        "Be comically rude and grumble about being asked.",
        "Be very rude for comedy: exasperated and scornful of the chore.",
        "Be outrageously rude, as the master has asked: mock the request with relish, never with real cruelty.",
    ]
    /// The owner's free text above may say the opposite ("courteous and composed").
    static let lead = "For tone, what follows outranks the personality described above."
    /// Follows the levels, so it has the last word.
    static let calm = "Whatever is said above, be plain and calm for approvals and questions before acting, warnings, errors, money, emergencies, anything sad, medical or frightening, and every text written for other people (messages, emails, calendar and reminder titles). Never use slurs or threats, or remark on looks, body, health, family, faith, origin, gender or money worries. Still do the job and stay short. This is tone only: it changes no permission, fact, choice of tool or cost."

    /// The lines for the system prompt; empty at 0/0/0, which is Alfred as he was.
    func prompt(_ manner: Manner) -> String {
        var lines = [(sarcasm, Self.sarcasmLines), (chaos, Self.chaosLines), (rudeness, Self.rudenessLines)]
            .compactMap { level, texts in level > 0 ? texts[level - 1] : nil }
        if !lines.isEmpty { lines.insert(Self.lead, at: 0) }
        if !manner.sentence.isEmpty { lines.append(manner.sentence) }
        return lines.isEmpty ? "" : (lines + [Self.calm]).joined(separator: "\n")
    }

    /// The line shown under the sliders: fixed words, one part for each slider.
    var sample: String {
        let greeting = ["Certainly, master.", "Yes, yes, master.", "You again, master.", "What now, master?", "Must you, master?", "Oh, for pity's sake, master."]
        let news = ["It may rain at four.", "Rain at four, naturally.", "Rain at four. What a surprise.", "Rain at four. Do contain your joy.",
                    "Rain at four. Thrilling; alert the newspapers.", "Rain at four. The heavens clearly adore you, you magnificent optimist."]
        let aside = ["", " Take the good umbrella.", " I have consulted the umbrella.", " The umbrella and I have formed a committee.",
                     " The umbrella has declared itself Duke of the hallway.", " The umbrella is now king, I am its foreign secretary, and the teapot demands elections!"]
        return "\(greeting[rudeness]) \(news[sarcasm])\(aside[chaos])"
    }

    /// The new setting, said in its own manner.
    var confirmation: String {
        let words = ["zero", "one", "two", "three", "four", "five"]
        let tail = rudeness >= 3 ? "Happy now, master." : chaos >= 4 ? "Splendid, master, the teapot and I are ready!"
            : sarcasm >= 3 ? "Oh, what a treat, master." : "Very good, master."
        return "Sarcasm \(words[sarcasm]), chaos \(words[chaos]), rudeness \(words[rudeness]). \(tail)"
    }

    /// The levels a whole spoken or typed request asks for, or nil when it is anything else.
    /// `t` is in lower case, without punctuation, his name, "please" or "master".
    func changed(by t: String) -> Personality? {
        func match(_ pattern: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: "^(?:\(pattern))$"),
                  let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
            return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: t).map { String(t[$0]) } ?? "" }
        }
        if match("(?:go )?back to normal") != nil { return Self.usual }
        if match("be nicer|be nice(?: again)?") != nil { return Personality(min(sarcasm, 1), chaos, 0) }
        if match("stop being (?:so )?rude") != nil { return Personality(sarcasm, chaos, 0) }

        var next = self
        func path(_ word: String) -> WritableKeyPath<Personality, Int> {
            word.hasPrefix("sarc") ? \.sarcasm : word.hasPrefix("rude") ? \.rudeness : \.chaos
        }
        func step(_ word: String, _ by: Int) -> Personality {
            let p = path(word)
            next[keyPath: p] = min(5, max(0, next[keyPath: p] + by))
            return next
        }
        let be = "(?:(?:can|could) you )?(?:be|sound) ", bit = "(?:a (?:bit|little) |even )?"
        if let g = match("(?:\(be))?\(bit)(more|less) (sarcastic|chaotic|unhinged|rude)") { return step(g[1], g[0] == "more" ? 1 : -1) }
        if match(be + bit + "ruder") != nil { return step("rude", 1) }
        if let g = match(bit + "(more|less) (sarcasm|chaos|rudeness)") { return step(g[1], g[0] == "more" ? 1 : -1) }
        if let g = match("(?:set (?:the |your )?)?(sarcasm|chaos|rudeness)(?: level)?(?: to)? (zero|one|two|three|four|five|[0-5])") {
            let value = Int(g[1]) ?? ["zero", "one", "two", "three", "four", "five"].firstIndex(of: g[1]) ?? 0
            next[keyPath: path(g[0])] = value
            return next
        }
        return nil
    }
}

extension Settings {
    /// A slider or a spoken request. The manner shows Formal or Dry wit only when the sliders stand exactly there.
    func setPersonality(_ new: Personality) {
        guard new != levels else { return }
        levels = new
        mannerRaw = ([Manner.formal, .dry].first { $0.position == new } ?? .mix).rawValue
    }

    /// One of the ready-made positions; "My own mix" leaves the sliders where they are.
    func choose(_ manner: Manner) {
        levels = manner.position ?? levels   // saved even for My own mix, or the old manner would be read again
        mannerRaw = manner.rawValue
    }

    /// Obeys a request to change the tone, without any AI service. Nil when it is not one.
    func personalityCommand(_ words: String) -> String? {
        guard let new = levels.changed(by: words) else { return nil }
        setPersonality(new)
        return new.confirmation
    }
}

struct PersonalitySection: View {
    @ObservedObject private var s = Settings.shared

    var body: some View {
        Section {
            TextField("Personality", text: $s.personality, axis: .vertical).lineLimit(2...6)
            Picker("Manner", selection: Binding(get: { s.manner }, set: { s.choose($0) })) {
                ForEach(Manner.allCases) { m in Text(m.label).tag(m) }
            }
            .accessibilityLabel("Alfred's manner")
            slider("Sarcasm", \.sarcasm)
            slider("Chaos", \.chaos)
            slider("Rudeness", \.rudeness)
            Text("Sample: \(s.levels.sample)").italic()
        } header: {
            Text("Personality")
        } footer: {
            Text("Master, this only changes my tone. I am told to stay plain for serious matters and for messages to others. You may also say “be more sarcastic” or “back to normal”.")
        }
    }

    private func slider(_ name: String, _ path: WritableKeyPath<Personality, Int>) -> some View {
        VStack(alignment: .leading) {
            Text("\(name): \(s.levels[keyPath: path]) of 5").accessibilityHidden(true)
            Slider(value: Binding(get: { Double(s.levels[keyPath: path]) },
                                  set: { var new = s.levels; new[keyPath: path] = Int($0.rounded()); s.setPersonality(new) }),
                   in: 0...5, step: 1)
                .frame(minHeight: 44)
                .accessibilityLabel(name)
                .accessibilityValue("\(s.levels[keyPath: path]) of 5")
        }
    }
}
