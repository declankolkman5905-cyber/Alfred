import XCTest
@testable import Jarvis

/// Its own class: on a Mac each test has its own process, so here the app's assistant is made with something due.
@MainActor final class ForgetStartTests: XCTestCase {
    func testStartWithAnExpiredExchange() async {
        let s = Settings.shared, was = s.keepDays
        let before = Files.read("history.json", as: [Turn].self)
        defer {
            s.keepDays = was
            Files.write("history.json", before ?? [])
            MemoryStore.shared.reload()
        }
        s.keepDays = 7
        Files.write("history.json", [Turn(u: "old words", a: "Noted.", date: Date() - 8 * 86400, service: "gemini")])
        MemoryStore.shared.reload()
        _ = Assistant.shared
        // In the simulator the assistant exists already, so ask as a start would.
        await Task { Forgetting.expire() }.value
        XCTAssertFalse(MemoryStore.shared.turns.contains { $0.u == "old words" })
    }
}
