import XCTest
@testable import Jarvis

final class RoutineRehearsalTests: XCTestCase {
    func testVoiceCommandsRecognizeExplicitAndQuestionForms() {
        XCTAssertEqual(
            RoutineRehearsalCommand.parse("Alfred, rehearse my Friday tidy up routine"),
            .rehearse(name: "friday tidy up", explicit: true)
        )
        XCTAssertEqual(
            RoutineRehearsalCommand.parse("What does Friday tidy up do?"),
            .rehearse(name: "friday tidy up", explicit: false)
        )
        XCTAssertNil(RoutineRehearsalCommand.parse("What is the weather today?"))
        XCTAssertNil(RoutineRehearsalCommand.parse("rehearse"))
    }

    func testFindsRoutineWithoutChangingItsSavedDefinition() {
        let routine = Routine(
            name: "Friday tidy up",
            steps: [
                RoutineStep(tool: "say", args: ["text": "Time to tidy!"]),
                RoutineStep(tool: "flashlight", args: ["on": "true"])
            ],
            on: true
        )
        let before = routine
        XCTAssertEqual(RoutineRehearsalRules.findRoutine(named: "friday tidy up", in: [routine]), routine)
        XCTAssertTrue(RoutineRehearsalRules.isReadOnly(before: before, after: routine))
    }

    func testUnlockedScriptExplainsStepsAndSaysNothingWasExecuted() throws {
        let routine = Routine(
            name: "Good night",
            steps: [
                RoutineStep(tool: "say", args: ["text": "Sleep well, master."]),
                RoutineStep(tool: "set_alarm", args: ["time": "07:00", "ask": "yes"]),
                RoutineStep(tool: "send_message", args: ["to": "Sam", "body": "On my way."])
            ]
        )

        let script = try RoutineRehearsalRules.make(for: routine, isLocked: false).get()
        let spoken = script.spoken
        XCTAssertTrue(spoken.contains("Good night, master."))
        XCTAssertTrue(spoken.contains("say “Sleep well, master.”"))
        XCTAssertTrue(spoken.contains("ask you first"))
        XCTAssertTrue(spoken.contains("prepare a text to Sam"))
        XCTAssertTrue(spoken.contains("you would still send it yourself"))
        XCTAssertTrue(spoken.contains("Nothing was executed or logged, master."))
    }

    func testLockedScriptHidesRoutineNameAndSavedArguments() throws {
        let routine = Routine(
            name: "Private evening",
            steps: [
                RoutineStep(tool: "say", args: ["text": "The spare key is under the blue pot."]),
                RoutineStep(tool: "send_message", args: ["to": "Sam", "body": "The code is 4821."])
            ]
        )

        let spoken = try RoutineRehearsalRules.make(for: routine, isLocked: true).get().spoken
        XCTAssertFalse(spoken.contains("Private evening"))
        XCTAssertFalse(spoken.contains("blue pot"))
        XCTAssertFalse(spoken.contains("Sam"))
        XCTAssertFalse(spoken.contains("4821"))
        XCTAssertTrue(spoken.contains("details are hidden"))
        XCTAssertTrue(spoken.contains("Nothing was executed or logged, master."))
    }

    func testReadOnlyStepsAreClearlyMarked() throws {
        let routine = Routine(
            name: "Morning check",
            steps: [
                RoutineStep(tool: "get_weather", args: ["place": "London"]),
                RoutineStep(tool: "list_events", args: ["day": "today"]),
                RoutineStep(tool: "list_reminders", args: ["scope": "today"]),
                RoutineStep(tool: "device_status")
            ]
        )

        let spoken = try RoutineRehearsalRules.make(for: routine, isLocked: false).get().spoken
        XCTAssertEqual(spoken.components(separatedBy: "This is a read-only step.").count - 1, 4)
    }

    func testInvalidOrUnknownStepsAreRefused() {
        let routine = Routine(name: "Broken", steps: [RoutineStep(tool: "mystery_tool")])
        XCTAssertThrowsError(try RoutineRehearsalRules.make(for: routine, isLocked: false).get())

        let invalidAlarm = Routine(name: "Broken alarm", steps: [
            RoutineStep(tool: "set_alarm", args: ["time": "sometime", "ask": "yes"])
        ])
        XCTAssertThrowsError(try RoutineRehearsalRules.make(for: invalidAlarm, isLocked: false).get())
    }

    func testEmptyAndOversizedRoutinesAreRefused() {
        XCTAssertThrowsError(try RoutineRehearsalRules.make(
            for: Routine(name: "Empty", steps: []), isLocked: false
        ).get())

        let long = Routine(name: "Too many", steps: Array(repeating: RoutineStep(tool: "say", args: ["text": "Hi"]), count: 9))
        XCTAssertThrowsError(try RoutineRehearsalRules.make(for: long, isLocked: false).get())
    }
}
