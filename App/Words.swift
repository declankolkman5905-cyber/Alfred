import SwiftUI

/// Sentences shown to the owner that depend on how Alfred is set.
enum Words {
    /// "It stays on this iPhone" is not true of what a cloud voice reads aloud.
    static func staysHere(_ plain: String, voice: String = Settings.shared.voiceEngine) -> String {
        guard let p = CloudProvider(rawValue: voice) else { return plain }
        return "What he reads aloud goes to \(p.label), your chosen voice."
    }

    static func memoryFooter(sharing: Bool, voice: String = Settings.shared.voiceEngine) -> String {
        let aloud = staysHere("", voice: voice)
        if sharing {
            return "Kept on this iPhone. What helps with a question goes to your AI service with it, unless you switch sharing off in Settings." + (aloud.isEmpty ? "" : " " + aloud)
        }
        return aloud.isEmpty ? "Your memories, notes and reports stay privately on this iPhone." : "Your memories, notes and reports are kept on this iPhone. " + aloud
    }

    static func clearHistory(_ count: Int) -> String {
        "\(count) \(count == 1 ? "exchange goes" : "exchanges go"), and this can't be undone. Summaries stay and may hold the same words. \(Forgetting.copies)"
    }

    /// Things no other screen would tell him he can say.
    static let sayings = ["Teach me about fractions", "Quiz me on the planets", "When do I have to leave?", "Remind me when I have to leave", "Get a second opinion",
                          "Undo that", "Make a problem note", "Lock down the lab", "Focus Shield for 45 minutes", "Shield status", "Note this for later: call the dentist", "Stand down"]
}

struct SayingsSection: View {
    var body: some View {
        Section("Things you can say") {
            ForEach(Words.sayings, id: \.self) { Text("“\($0)”").fixedSize(horizontal: false, vertical: true) }
        }
    }
}

extension Assistant {
    /// A question tapped on another tab: its answer is only written on Alfred's own.
    func askFromAnotherTab(_ text: String) {
        homeAsked += 1
        ask(text, speak: true)
    }
}
