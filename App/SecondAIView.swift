import SwiftUI

/// Settings: the second free AI. Opening this page is what fetches the public list of models.
struct SecondAIView: View {
    @ObservedObject private var s = Settings.shared
    @State private var models: [String]?
    @State private var note = ""

    var body: some View {
        Form {
            Section {
                Toggle("Second free AI when Gemini is used up", isOn: $s.secondAI)
            } footer: {
                Text("\(SecondAI.privacy) It only gets plain questions, never your memories, screen, reminders, calendar or contacts. It needs your own OpenRouter key, under AI brain.")
            }
            Section("Free model") {
                if !s.secondModel.isEmpty { Text("Chosen: \(s.secondModel)").fixedSize(horizontal: false, vertical: true) }
                if !note.isEmpty { Text(note).fixedSize(horizontal: false, vertical: true) }
                if let models {
                    ForEach(models, id: \.self) { m in
                        Button { note = SecondAI.choose(m) ?? "" } label: {
                            HStack {
                                Text(m).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                if m == s.secondModel { Image(systemName: "checkmark").accessibilityHidden(true) }
                            }
                            .frame(minHeight: 44)
                        }
                        .accessibilityAddTraits(m == s.secondModel ? .isSelected : [])
                    }
                } else {
                    ProgressView().accessibilityLabel("Reading the list of free models")
                }
            }
        }
        .eveningPage()
        .navigationTitle("Second free AI")
        .task {
            let found = await SecondAI.open()
            (models, note) = (found.models, found.note)
        }
    }
}
