import SwiftUI

/// Tutor mode and the quiz. They add a few lines to what the model is told, and nothing else: no tool, permission,
/// cost or choice of service. Kept in memory only, so a restart ends them.
@MainActor
final class Tutor: ObservableObject {
    static let shared = Tutor()
    static let lasts: TimeInterval = 3600

    @Published private(set) var tutoring = false
    @Published private(set) var quizzing = false
    private var lastQuestion = Date.distantPast

    var on: Bool { tutoring || quizzing }
    /// What VoiceOver says of the mark; nil when there is no mark.
    var markLabel: String? { quizzing ? "The quiz is on" : tutoring ? "Tutor mode is on" : nil }

    func end() {
        tutoring = false
        quizzing = false
    }

    /// For "undo that".
    func put(tutoring: Bool, quizzing: Bool) { (self.tutoring, self.quizzing, lastQuestion) = (tutoring, quizzing, Date()) }

    func expire(at now: Date = Date()) {
        if on && now.timeIntervalSince(lastQuestion) >= Self.lasts { end() }
    }

    /// Takes each question of the owner's, in lowercase words without punctuation or his name. A returned line is
    /// Alfred's whole answer; nil lets the question go on to the model.
    func heard(_ words: String, at now: Date = Date()) -> String? {
        expire(at: now)
        lastQuestion = now
        var t = words
        while let lead = ["hey ", "ok ", "okay ", "can you ", "could you ", "will you "].first(where: { t.hasPrefix($0) }) { t.removeFirst(lead.count) }
        func said(_ pattern: String) -> Bool { t.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil }

        if said("(?:(?:turn on|switch on|start) )?tutor mode(?: on)?|turn tutor mode on") {
            (tutoring, quizzing) = (true, false)
            return "Tutor mode, master. What shall we work on?"
        }
        if said("(?:stop (?:the )?(?:tutoring|teaching)(?: me)?|(?:stop|end|exit|quit|cancel|turn off|switch off) (?:the )?tutor mode|(?:turn )?(?:the )?tutor mode off)(?: (?:for )?now)?") {
            let was = on
            end()
            return was ? "Very good, master. Tutor mode is off." : "Tutor mode is already off, master."
        }
        // These go on to the model: it has the thread, so it can answer or give the score.
        if said("just tell me(?: the answer)?") {
            tutoring = false   // in a quiz it asks for one answer, and the quiz goes on
        } else if said("(?:stop|end|quit|cancel) (?:(?:the|this|my) )?quiz|stop quizzing(?: me)?") {
            quizzing = false
        } else if said("quiz me (?:on|about) .+") {
            quizzing = true
        } else if said("(?:help me learn|teach me) .+") && !said("teach me (?:a lesson|a thing or two)\\b.*|teach me (?:a joke|a new word|something(?: new)?)(?: today)?") {
            (tutoring, quizzing) = (true, false)
        }
        return nil
    }

    /// The model says this after the fifth question, as the quiz note asks.
    func answered(_ reply: String) {
        if quizzing && reply.lowercased().contains("that ends the quiz") { quizzing = false }
    }

    /// For the model, only while a mode is on.
    var note: String {
        expire()
        if quizzing {
            return "QUIZ: Ask five questions on the topic the user named, one at a time, and wait for each answer. Say whether it was right, give the right answer if not, and keep the score in the conversation. Until the fifth, end with the next question. After the fifth answer give the score and say “That ends the quiz.” Keep it short enough to say aloud, with formulas also in words. Never invent facts; say when you are unsure. Do actions and unrelated questions as usual."
        }
        guard tutoring else { return "" }
        return "TUTOR MODE: The user is learning; help them understand rather than just answering. First find out what they know with one question. Go one step at a time, with a hint before any solution. Check their step and say exactly where it goes wrong. Give the full solution only after three tries or when they plainly ask. Use simple words, keep it short enough to say aloud, and say formulas in words too. At the end of a topic ask one tiny practice question. Never invent facts; say when you are unsure. With a photo or shared screen of an exercise, state the exercise once so you keep it. When you want their answer, end with that question. Do actions and unrelated questions as usual."
    }
}

/// The small mark on the main screen. A tap ends the mode.
struct TutorMark: View {
    @ObservedObject private var tutor = Tutor.shared

    var body: some View {
        if let label = tutor.markLabel {
            Button { tutor.end() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "graduationcap.fill")
                    Text(tutor.quizzing ? "Quiz" : "Tutor mode").lineLimit(1).minimumScaleFactor(0.6)
                    Image(systemName: "xmark.circle.fill")
                }
                .font(.caption)
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .background(Capsule().stroke(Theme.accent.opacity(0.5)).padding(.vertical, 6))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityLabel(label)
            .accessibilityHint("Ends it")
            // Takes the mark away once an hour has passed with no question.
            .task {
                while !Task.isCancelled {
                    tutor.expire()
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                }
            }
        }
    }
}
