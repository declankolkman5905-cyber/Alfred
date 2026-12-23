import XCTest
@testable import Jarvis

/// The "Float over other apps" switch: off on a new install, and kept for the next launch.
final class FloatButlerSettingTests: XCTestCase {
    private let key = "floatButler"

    override func setUp() {
        super.setUp()
        // No saved value is the same as a new install.
        UserDefaults.standard.removeObject(forKey: key)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: key)
        super.tearDown()
    }

    func testTheSwitchIsOffOnANewInstall() {
        XCTAssertFalse(Settings().floatButler)
    }

    func testTheSwitchIsRemembered() {
        let first = Settings()
        first.floatButler = true
        XCTAssertTrue(Settings().floatButler)   // the next launch reads true back
        first.floatButler = false
        XCTAssertFalse(Settings().floatButler)
    }

    func testTheFloatingButlerIsSupportedOnIPhone() {
        XCTAssertTrue(FloatingButler.isSupported)
    }
}
