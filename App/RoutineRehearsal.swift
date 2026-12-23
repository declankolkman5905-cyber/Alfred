import Foundation

enum RoutineRehearsalCommand: Equatable {
    case rehearse(name: String, explicit: Bool)

    /// "rehearse <name>" is explicit; "what does <name> do?" is only claimed when a routine matches.
    static func parse(_ text: String) -> RoutineRehearsalCommand? {
        let words = Assistant.nameless(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }

        let explicit: Bool
        var name: String
        if words.hasPrefix("rehearse ") {
            explicit = true
            name = String(words.dropFirst("rehearse ".count))
        } else if words.hasPrefix("what does "), words.hasSuffix(" do") {
            explicit = false
            name = String(words.dropFirst("what does ".count).dropLast(" do".count))
        } else {
            return nil
        }

        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("my ") { name = String(name.dropFirst(3)) }
        if name.hasPrefix("the ") { name = String(name.dropFirst(4)) }
        if name.hasPrefix("routine ") { name = String(name.dropFirst(8)) }
        if name.hasSuffix(" routine") { name = String(name.dropLast(" routine".count)) }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return .rehearse(name: name, explicit: explicit)
    }
}

enum RoutineRehearsalProblem: Error, Equatable {
    case noSteps
    case tooManySteps
    case invalidStep(String)
}

struct RoutineRehearsalScript: Equatable {
    let lines: [String]

    var spoken: String {
        lines.joined(separator: " ") + " Nothing was executed or logged, master."
    }
}

/// Builds a spoken dry-run from the saved definition only. It never calls Tools.run, opens a sheet,
/// changes the routine, or records an ActionLog entry.
enum RoutineRehearsalRules {
    static func make(for routine: Routine, isLocked: Bool) -> Result<RoutineRehearsalScript, RoutineRehearsalProblem> {
        guard !routine.steps.isEmpty else { return .failure(.noSteps) }
        guard routine.steps.count <= Routines.mostSteps else { return .failure(.tooManySteps) }

        for step in routine.steps {
            if let problem = Routines.stepProblem(step) {
                return .failure(.invalidStep(problem))
            }
        }

        var lines: [String] = []
        if isLocked {
            lines.append("I can rehearse the structure, but the saved routine details are hidden while your iPhone is locked, master.")
        } else {
            lines.append("\(routine.name), master. Here is the plan.")
        }

        for (index, step) in routine.steps.enumerated() {
            guard let kind = StepKind.of(step.tool) else {
                return .failure(.invalidStep("I don't know that step, master."))
            }
            lines.append(stepLine(step, kind: kind, number: index + 1,
                                  count: routine.steps.count, isLocked: isLocked))
        }

        return .success(RoutineRehearsalScript(lines: lines))
    }

    private static func stepLine(_ step: RoutineStep, kind: StepKind,
                                 number: Int, count: Int, isLocked: Bool) -> String {
        let prefix = "Step \(number) of \(count): "
        guard !isLocked else {
            return prefix + "\(kind.title). Saved details are hidden while your iPhone is locked."
        }

        let values = kind.fields.compactMap { field -> String? in
            guard let value = step.args[field.key], !value.isEmpty else { return nil }
            return "\(field.label.lowercased()) \(Routines.shown(value))"
        }
        let details = values.isEmpty ? "" : " (" + values.joined(separator: ", ") + ")"

        switch step.tool {
        case "say":
            let phrase = step.args["text"] ?? ""
            return prefix + "say “\(phrase)”."
        case "send_message":
            return prefix + "prepare a text to \(step.args["to"] ?? "the saved recipient")\(details); you would still send it yourself."
        case "send_email":
            return prefix + "prepare an email\(details); you would still send it yourself."
        case "call":
            return prefix + "prepare a call to \(step.args["number"] ?? "the saved number"); you would still place the call yourself."
        case "open_app", "run_shortcut", "play_music", "directions":
            return prefix + "\(kind.deed)\(details). Alfred would use the normal approval path, and this rehearsal opens nothing."
        case "get_weather", "list_events", "list_reminders", "device_status":
            return prefix + "\(kind.deed)\(details). This is a read-only step."
        default:
            let asksFirst = step.tool == "set_alarm" && step.args["ask"] == "yes"
            let approval = asksFirst
                ? " Alfred would ask you first when the routine is run."
                : " The real step would go through Alfred's existing approval rules."
            return prefix + "\(kind.deed)\(details).\(approval)"
        }
    }

    static func findRoutine(named name: String, in routines: [Routine]) -> Routine? {
        let wanted = Assistant.nameless(name)
        return routines.first { Assistant.nameless($0.name) == wanted }
    }

    /// A rehearsal is informational: the saved routine is returned unchanged.
    static func isReadOnly(before: Routine, after: Routine) -> Bool {
        before == after
    }
}
