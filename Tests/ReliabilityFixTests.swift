import XCTest
@testable import Jarvis

/// Regression checks for the safety and reliability review: bad times, event order, emoji spacing,
/// web URL guards, tool allowlists, and news retries.
final class ReliabilityFixTests: XCTestCase {
    func testInvalidClockTimesAreRejected() {
        for bad in ["25:00", "24:00", "12:60", "7:75", "13pm", "13 pm", "0 am", "2027-02-30", "2027-03-26T24:00"] {
            XCTAssertNil(Tools.parseWhen(bad), bad)
        }
        XCTAssertNotNil(Tools.parseWhen("07:00"))
        XCTAssertNotNil(Tools.parseWhen("12:30 am"))
        XCTAssertNotNil(Tools.parseWhen("12:00 pm"))
        XCTAssertNotNil(Tools.parseWhen("2027-03-26T10:00"))
    }

    func testSpeakableCollapsesSpaceLeftByEmoji() {
        XCTAssertEqual(Agent.speakable("Hi 😀 there 🚀"), "Hi there")
        XCTAssertEqual(Agent.speakable("  Hello   world  "), "Hello world")
    }

    func testReadPageRefusesLocalAndPrivateAddresses() {
        let blocked = ["http://localhost:8080/", "http://127.0.0.1/", "http://192.168.1.1/admin",
                       "http://10.0.0.1/", "http://172.16.0.1/", "http://169.254.169.254/latest/meta-data/",
                       "http://100.64.0.1/", "http://[::1]/", "http://[fd00::1]/", "http://router.local/",
                       "http://8.8.8.8@127.0.0.1/", "file:///etc/passwd", "ftp://example.com/file",
                       "http://2130706433/", "http://127.1/", "http://router/"]
        for bad in blocked { XCTAssertNotNil(Web.pageURLProblem(bad), bad) }
        for good in ["https://example.com/page", "http://example.com", "https://8.8.8.8/"] {
            XCTAssertNil(Web.pageURLProblem(good), good)
        }
        XCTAssertFalse(Web.isLocalHost("localhost"))
        XCTAssertFalse(Web.hostIsPublicSync("localhost"))
        XCTAssertTrue(Web.isLocalHost("192.168.1.1"))
        XCTAssertFalse(Web.isLocalHost("8.8.8.8"))
    }

    func testNewsRetriesAfterRateLimit() async {
        let oldFetch = Web.newsFetch, oldPause = Web.newsPause
        defer { Web.newsFetch = oldFetch; Web.newsPause = oldPause }
        var calls = 0
        let rss = "<rss><channel><item><title>Market &amp; trade</title></item></channel></rss>"
        Web.newsFetch = { _ in
            calls += 1
            return calls == 1 ? (429, "Too many requests") : (200, rss)
        }
        Web.newsPause = { _ in await Task.yield() }
        let out = await Web.news("")
        XCTAssertEqual(calls, 2)
        XCTAssertTrue(out.contains("Top headlines:"), out)
        XCTAssertTrue(out.contains("Market & trade"), out)
    }

    @MainActor func testToolsRefuseAnythingNotAllowed() async {
        let env = ToolEnv(userText: "test")
        env.allowedTools = ["get_weather"]
        let remembered = await Tools.run("remember", ["fact": "User likes cake"], env: env)
        XCTAssertTrue(remembered.contains("isn't available here"), remembered)
        let nested = await Tools.run("run_agent", ["name": "Researcher", "task": "anything"], env: env)
        XCTAssertTrue(nested.contains("isn't available here"), nested)
    }

    @MainActor func testCreateEventRejectsEndBeforeStart() async {
        let env = ToolEnv(userText: "create a meeting")
        env.allowedTools = ["create_event"]
        let out = await Tools.run("create_event", ["title": "Tea", "start": "2030-01-01T10:00", "end": "2030-01-01T09:00"], env: env)
        XCTAssertTrue(out.contains("before the start"), out)
        XCTAssertEqual(env.failureCode, "bad_input")
    }
}
