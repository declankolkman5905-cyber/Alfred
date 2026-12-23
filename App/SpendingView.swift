import SwiftUI
import UltronKit

/// Settings, Spending: the owner's prices, cap, window and Longest reply, the meter's
/// status, and the owner-only reset. Every price field is empty until the owner fills it.
struct SpendingSection: View {
    @ObservedObject private var s = Settings.shared
    @State private var snap = SpendSnapshot()
    /// Price drafts by price key; a model has "<key>|in" and "<key>|out", a voice has "<key>|in".
    @State private var drafts: [String: String] = [:]
    @State private var cap = ""
    @State private var windowHours = ""
    @State private var longestReply = ""
    @State private var phrase = ""
    @State private var note = ""
    @State private var resetting = false
    /// Cloud voices with a saved key. Filled off the main thread; reading the Keychain per redraw is slow.
    @State private var voiceKeys: Set<String> = []
    /// AI services with a saved key.
    @State private var brainKeys: Set<Provider> = []
    /// Price keys whose fields the owner has typed in since they were last filled or saved. Only these
    /// can change or remove a saved price; a row never shown or never filled keeps its price.
    @State private var edited: Set<String> = []

    private struct Row: Hashable { let key: String; let title: String; let voice: Bool }

    private var rows: [Row] {
        let models = ModelChoice.priced(home: s.provider, homeModels: s.modelList, keys: brainKeys, local: s.localForEveryday ? s.localModel.trimmingCharacters(in: .whitespaces) : "",
                                        spare: s.secondAI ? s.secondModel : "")
            .map { Row(key: Spending.modelKey($0.0, $0.1), title: $0.1, voice: false) }
        let voices = CloudProvider.allCases
            .filter { s.voiceEngine == $0.rawValue || voiceKeys.contains($0.rawValue) }
            .map { Row(key: Spending.voiceKey($0, CloudVoice.model($0)), title: "\($0.label) voice (\(CloudVoice.model($0)))", voice: true) }
        return (models + voices).filter { !s.freeOnly || SpendRules.canBeFree($0.key) }
    }

    var body: some View {
        Section {
            Toggle("Only free services", isOn: $s.freeOnly)
            if s.freeOnly && rows.contains(where: { $0.key.hasPrefix("gemini:") }) {
                Button("My Gemini key is free: fill in 0") {
                    for row in rows where row.key.hasPrefix("gemini:") {
                        draft(row.key, "in").wrappedValue = "0"
                        draft(row.key, "out").wrappedValue = "0"
                    }
                    note = "Filled in 0 for Gemini. Now tap Save prices."
                }
            }
            ForEach(rows, id: \.self) { row in
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.title).font(.subheadline)
                    if row.voice {
                        amount("$ per million characters", draft(row.key, "in"))
                    } else {
                        amount("Input, $ per million tokens", draft(row.key, "in"))
                        amount("Output, $ per million tokens", draft(row.key, "out"))
                    }
                }
            }
            Button("Save prices") { savePrices() }

            amount("Cap, in $", $cap)
            amount("Window, in hours", $windowHours)
            amount("Longest reply, in tokens", $longestReply, .numberPad)
            Button("Save limits") { saveLimits() }

            if let st = snap.status {
                LabeledContent("Spent in the window", value: dollars(st.windowSpendMicros))
                LabeledContent("Reserved", value: dollars(st.reservedMicros))
                LabeledContent("Cap", value: dollars(st.capMicros))
                LabeledContent("Cloud calls paused", value: st.circuitOpen ? "Yes" : "No")
            }
            if let problem = snap.problem { Text(problem).foregroundStyle(.red) }

            TextField("Type \(Spending.resetPhrase) to reset", text: $phrase)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button(resetting ? "Waiting for Face ID…" : "Reset spending", role: .destructive) { reset() }
                .disabled(phrase != Spending.resetPhrase || resetting)
            if !note.isEmpty { Text(note).font(.footnote) }
        } header: {
            Text("Spending")
        } footer: {
            Text((s.freeOnly ? "Only free services is on: Claude, ChatGPT and Bland charge for every use and are never called, and anything else only at a price of 0. A Gemini key is free only while its Google project has no billing; Alfred can't see that, so check it at aistudio.google.com. " : "")
                 + "Enter prices from each company's pricing page, in dollars. A model or voice with no price is never called. Cloud calls stop when the cap is reached within the window; only you can reset spending.")
        }
        .onAppear { refresh(fillFields: true); loadKeys() }
        .onReceive(NotificationCenter.default.publisher(for: Keychain.changed)) { _ in loadKeys() }
    }

    /// A number with its name beside it, which stays when the field is filled.
    private func amount(_ name: String, _ text: Binding<String>, _ keys: UIKeyboardType = .decimalPad) -> some View {
        LabeledContent(name) {
            TextField("Not set", text: text).keyboardType(keys).multilineTextAlignment(.trailing).accessibilityLabel(name)
        }
    }

    private func draft(_ key: String, _ field: String) -> Binding<String> {
        Binding(get: { drafts[key + "|" + field] ?? "" },
                set: { drafts[key + "|" + field] = $0; edited.insert(key) })
    }

    /// Fills the fields of every saved price, shown or not, except those the owner has edited.
    private func fillDrafts(from prices: [String: ModelPrice]) {
        for (key, p) in prices where !edited.contains(key) {
            drafts[key + "|in"] = dollarText(p.inputMicrosPerMillion)
            drafts[key + "|out"] = dollarText(p.outputMicrosPerMillion)
        }
    }

    // MARK: saving

    private func savePrices() {
        // Only rows the owner edited are read; every other saved price is kept as it is.
        var fields: [String: ModelPrice] = [:]
        var editedRows: Set<String> = []
        for row in rows where edited.contains(row.key) {
            editedRows.insert(row.key)
            let input = Dollars.parse(drafts[row.key + "|in"] ?? "")
            let output = row.voice ? input : Dollars.parse(drafts[row.key + "|out"] ?? "")
            switch (input, output) {
            case (.empty, .empty):
                break
            case (.invalid(let why), _), (_, .invalid(let why)):
                note = "\(row.title): \(why)"; return
            case (.value(let i), .value(let o)):
                guard i <= PriceTable.maxPrice, o <= PriceTable.maxPrice else {
                    note = "\(row.title): a price above $\(dollarText(PriceTable.maxPrice)) per million looks like a typo."; return
                }
                // A voice is charged per character as input; it has no output.
                fields[row.key] = row.voice ? ModelPrice(inputMicrosPerMillion: i, outputMicrosPerMillion: 0)
                                            : ModelPrice(inputMicrosPerMillion: i, outputMicrosPerMillion: o)
            default:
                note = "\(row.title): fill in both prices, or clear both to remove them."; return
            }
        }
        let target = SpendRules.pricesToSave(saved: snap.prices, fields: fields, edited: editedRows)
        var changes: [(String, ModelPrice?)] = []
        for key in Set(snap.prices.keys).union(target.keys) where snap.prices[key] != target[key] {
            changes.append((key, target[key]))
        }
        do {
            var saved = false
            for (key, price) in changes { saved = try Spending.shared.setPrice(key, price) || saved }
            note = saved ? "Prices saved." : "No price changes to save."
            edited.subtract(editedRows)
        } catch let e as JarvisError {
            note = e.message
        } catch {
            note = "The prices couldn't be saved. Try again."
        }
        refresh(fillFields: false)
    }

    private func saveLimits() {
        guard case .value(let capMicros) = Dollars.parse(cap), capMicros > 0 else {
            note = "Enter the cap in dollars, above zero, like 5 or 2.50."; return
        }
        guard case .value(let hoursMicros) = Dollars.parse(windowHours) else {
            note = "Enter the window as a number of hours, like 24."; return
        }
        // Hours with up to six decimals, to whole seconds.
        let (product, overflow) = hoursMicros.multipliedReportingOverflow(by: 3_600)
        let seconds = product / 1_000_000
        guard !overflow, seconds >= 60 else { note = "The window must be at least one minute."; return }
        guard let reply = UInt64(longestReply.trimmingCharacters(in: .whitespaces)), reply > 0 else {
            note = "Longest reply must be a whole number of tokens above zero."; return
        }
        let base = snap.settings
        do {
            let settings = try MeterSettings(capMicros: capMicros, windowSecs: seconds,
                                             maxConcurrentCalls: base?.maxConcurrentCalls ?? Spending.defaultMaxConcurrentCalls,
                                             maxInputTokens: base?.maxInputTokens ?? Spending.defaultMaxInputTokens,
                                             maxOutputTokens: reply)
            note = try Spending.shared.setLimits(settings) ? "Limits saved." : "No limit changes to save."
        } catch let e as JarvisError {
            note = e.message
        } catch MeterError.invalidSettings {
            note = "Longest reply is too large."
        } catch {
            note = "The limits couldn't be saved. Try again."
        }
        refresh(fillFields: false)
    }

    private func reset() {
        resetting = true
        note = ""
        let typed = phrase
        Task.detached {
            let message: String
            do {
                try Spending.shared.resetSpending(phrase: typed)
                message = "Spending reset. Cloud calls can run again."
            } catch {
                message = error.localizedDescription
            }
            await MainActor.run {
                note = message
                phrase = ""
                resetting = false
                refresh(fillFields: false)
            }
        }
    }

    // MARK: loading

    /// The services with a key, for their price rows. The second free AIs are not in the usual order.
    nonisolated static func brains(hasKey: (Provider) -> Bool) -> Set<Provider> {
        Set((ModelChoice.order + [.openrouter, .groq]).filter(hasKey))
    }

    /// Checks which voices have a saved key, off the main thread, without reading any key.
    private func loadKeys() {
        Task.detached {
            let saved = Set(CloudProvider.allCases.filter { Keychain.has($0.keyAccount) }.map(\.rawValue))
            let brains = Self.brains { Keychain.has("key." + $0.rawValue) }
            await MainActor.run { voiceKeys = saved; brainKeys = brains; fillDrafts(from: snap.prices) }
        }
    }

    /// Reads the meter off the main thread; with `fillFields` it also fills the fields from what is saved.
    private func refresh(fillFields: Bool) {
        Task.detached {
            let next = Spending.shared.snapshot()
            await MainActor.run {
                snap = next
                guard fillFields else { NotificationCenter.default.post(name: Spending.changed, object: nil); return }
                fillDrafts(from: next.prices)
                if let st = next.settings {
                    cap = dollarText(st.capMicros)
                    let (scaled, overflow) = st.windowSecs.multipliedReportingOverflow(by: 1_000_000)
                    windowHours = overflow ? String(st.windowSecs / 3_600) : dollarText(scaled / 3_600)
                    longestReply = String(st.maxOutputTokens)
                } else if longestReply.isEmpty {
                    longestReply = String(Spending.defaultMaxOutputTokens)
                }
            }
        }
    }

    private func dollars(_ micros: UInt64) -> String { "$" + dollarText(micros) }
}

/// "0.30" ↔ 300000 micro-dollars, without floating point.
private enum Dollars: Equatable {
    case empty, value(UInt64), invalid(String)

    static func parse(_ text: String) -> Dollars {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("$") { t.removeFirst() }
        if t.isEmpty { return .empty }
        let parts = t.split(separator: t.contains(",") ? "," : ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              !(parts[0].isEmpty && (parts.count == 1 || parts[1].isEmpty)) else {
            return .invalid("use only digits and one decimal point, like 0.30.")
        }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= 6 else { return .invalid("use at most six digits after the decimal point.") }
        guard let whole = UInt64(parts[0].isEmpty ? "0" : String(parts[0])),
              let micros = UInt64(fraction.padding(toLength: 6, withPad: "0", startingAt: 0)) else {
            return .invalid("that number is too large.")
        }
        let (scaled, o1) = whole.multipliedReportingOverflow(by: 1_000_000)
        let (sum, o2) = scaled.addingReportingOverflow(micros)
        return o1 || o2 ? .invalid("that number is too large.") : .value(sum)
    }
}

/// Micro-units as a plain decimal: 300000 → "0.3", 5000000 → "5".
private func dollarText(_ micros: UInt64) -> String {
    let whole = micros / 1_000_000, rest = micros % 1_000_000
    guard rest > 0 else { return String(whole) }
    var fraction = String(rest)
    fraction = String(repeating: "0", count: 6 - fraction.count) + fraction
    while fraction.hasSuffix("0") { fraction.removeLast() }
    return "\(whole).\(fraction)"
}
