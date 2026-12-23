import SwiftUI

/// Settings: which AI answers what right now, and why.
struct WhoAnswersSection: View {
    @ObservedObject private var s = Settings.shared
    @State private var lines: [String] = []

    /// Changes with every setting the lines depend on.
    private var settings: String {
        "\(s.providerRaw)|\(s.model)|\(s.useOtherServices)|\(s.freeOnly)|\(s.claudeForHard)|\(s.localForEveryday)|\(s.localModel)|\(s.baseURL)|\(s.screenMode)|\(s.secondAI)|\(s.secondModel)"
    }

    var body: some View {
        Section {
            ForEach(lines, id: \.self) { Text($0).font(.subheadline).fixedSize(horizontal: false, vertical: true) }
            Toggle("Small local AI for everyday talk", isOn: $s.localForEveryday)
            if s.localForEveryday {
                TextField("Address, e.g. \(LocalBrain.suggestedAddress)", text: $s.baseURL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .accessibilityLabel("Address of the small local AI")
                TextField("Model, e.g. \(LocalBrain.suggestedModel)", text: $s.localModel)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel("Model of the small local AI")
            }
            if s.localForEveryday || s.providerRaw == Provider.custom.rawValue {
                Stepper("Talk and memories for your own AI: about \(s.smallBudget) tokens, besides Alfred's rules and tools", value: $s.smallBudget, in: 500...32_000, step: 500)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Use Claude for hard research", isOn: $s.claudeForHard)
            NavigationLink("Second free AI") { SecondAIView() }
        } header: {
            Text("Who answers what")
        } footer: {
            Text("The small local AI runs on your own computer, on the same network, and gets no memories, tools or private text. If it doesn't answer within 4 seconds, \(s.provider.short) does. Claude charges for every question. It also needs its key, its price and “Only free services” off.")
        }
        .onAppear { refresh() }
        .onChange(of: settings) { _, _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: Keychain.changed)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: Spending.changed)) { _ in refresh() }
    }

    /// Reads the Keychain and the spending files, so off the main thread.
    private func refresh() {
        Task.detached {
            let new = WhoAnswers.lines(LLM.facts())
            await MainActor.run { lines = new }
        }
    }
}
