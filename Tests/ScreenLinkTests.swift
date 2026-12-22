import XCTest
@testable import Jarvis

/// The shared folder's name, the state of a share, and the pictures from before Alfred was opened.
final class ScreenLinkTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

    private func profile(_ groups: String) -> Data {
        Data([0x30, 0x82, 0xFF]) + Data("""
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>ExpirationDate</key><date>2026-12-29T10:00:00Z</date>\
        <key>Entitlements</key><dict>\(groups)</dict></dict></plist>
        """.utf8) + Data([0x00, 0xA0])
    }

    func testTheGroupsAreReadFromTheSignedProfile() {
        let some = profile("<key>com.apple.security.application-groups</key><array><string>group.a</string><string>group.b</string></array>")
        XCTAssertEqual(InstallProfile.groups(some), ["group.a", "group.b"])
        XCTAssertEqual(InstallProfile.groups(profile("")), [])
        XCTAssertEqual(InstallProfile.groups(Data("not a profile".utf8)), [])
        XCTAssertNotNil(InstallProfile.plist(some)?["ExpirationDate"] as? Date)
    }

    func testBothSidesTryTheSameGrantedGroupFirst() {
        let mine = "group.com.myjarvis.app.A1B2C3D4E5"
        func first(_ app: [String], _ ext: [String], _ id: String, alt: [String] = []) -> String? {
            ShareFolder.names(app: app, ext: ext, alt: alt, bundleID: id).first
        }
        for id in ["com.myjarvis.app.A1B2C3D4E5", "com.myjarvis.app.A1B2C3D4E5.broadcast"] {
            XCTAssertEqual(first([], [], id), mine)                                   // no profile: the usual name
            XCTAssertEqual(first(["group.x", mine], ["group.x", mine], id), mine)
            XCTAssertEqual(first(["group.x", "group.y"], ["group.y"], id), "group.y") // another signer's own names
            XCTAssertEqual(first([mine, mine + ".2"], [mine + ".2"], id), mine + ".2") // only this one is in both
            XCTAssertEqual(first([], [], id, alt: ["group.alt"]), "group.alt")
        }
        XCTAssertEqual(ShareFolder.names(app: [], ext: [], alt: [], bundleID: "com.myjarvis.app"), ["group.com.myjarvis.app"])
    }

    private func status(alive: Double, changed: Double? = nil, saved: Double? = nil, ended: Double? = nil) -> ShareStatus {
        var s = ShareStatus(started: t0)
        s.alive = at(alive); s.changed = changed.map(at); s.saved = saved.map(at); s.ended = ended.map(at)
        return s
    }

    func testAStillScreenStaysLiveAndABrokenOrEndedShareDoesNot() {
        func state(_ s: ShareStatus?, _ now: Double, captured: Bool = false) -> ShareState { .of(s, now: at(now), captured: captured) }
        XCTAssertEqual(state(status(alive: 600, changed: 5, saved: 600), 601), .live(still: 596))
        XCTAssertEqual(state(status(alive: 600, changed: 600, saved: 600), 607), .lost)
        XCTAssertEqual(state(status(alive: 600, changed: 600, saved: 600), 607, captured: true), .unseen)
        XCTAssertEqual(state(status(alive: 600, changed: 600, saved: 600, ended: 600), 601), .ended)
        XCTAssertEqual(state(status(alive: 600, changed: 600, saved: 590), 601), .noPicture)     // saving fails
        XCTAssertEqual(state(status(alive: 3), 3), .starting)
        XCTAssertEqual(state(status(alive: 11), 11), .noPicture)
        XCTAssertEqual(state(status(alive: 600, changed: 600, saved: 600), 400), .lost)          // the clock was set back
        XCTAssertEqual(state(nil, 0), .never)
        XCTAssertEqual(state(nil, 0, captured: true), .unseen)
    }

    func testAShareRunsFromTheTapOnStartBroadcast() {
        for s in [ShareState.live(still: 0), .starting, .noPicture] { XCTAssertTrue(s.isRunning) }
        for s in [ShareState.noExtension, .noFolder, .never, .ended, .lost, .unseen] { XCTAssertFalse(s.isRunning) }
    }

    func testEveryTroubleSaysWhatToDo() {
        for s in [ShareState.noExtension, .noFolder, .never] { XCTAssertTrue(s.line.contains("screenshot"), s.line) }
        for s in [ShareState.never, .ended, .lost, .unseen] { XCTAssertTrue(s.line.contains("Start Broadcast"), s.line) }
        XCTAssertEqual(ShareState.age(0.2), "1 second")
        XCTAssertEqual(ShareState.age(89), "89 seconds")
        XCTAssertEqual(ShareState.age(100), "2 minutes")
    }

    func testThePictureFromBeforeAlfredIsNeverOlderThanTenMinutes() {
        for maxAge in [nil, 600, 3600] as [TimeInterval?] {
            XCTAssertEqual(ShareState.before(age: 600, maxAge: maxAge), .use)
            XCTAssertEqual(ShareState.before(age: 601, maxAge: maxAge), .tooOld)
        }
        XCTAssertEqual(ShareState.before(age: 31, maxAge: 30), .tooOld)
        XCTAssertEqual(ShareState.before(age: nil, maxAge: nil), .onlyAlfred)
    }

    func testATooOldPictureIsNotSaidToBeOnlyAlfred() {
        XCTAssertEqual(ShareState.before(age: 700, maxAge: 600).why, ShareState.oldPicture)
        XCTAssertEqual(ShareState.before(age: nil, maxAge: 600).why, ShareState.onlyAlfred)
        XCTAssertTrue(ShareState.oldPicture.contains("more than ten minutes old"))
        XCTAssertLessThan(ShareState.oldPicture.split(separator: " ").count, 30)
    }

    func testThePicturesFromBeforeAlfredAreFound() {
        var r = RecentPictures()
        for s in 0..<20 { r.add(Data((s < 15 ? "chess" : s < 18 ? "home" : "alfred").utf8), at: at(Double(s))) }
        let was = r.before(at(18.5))     // Alfred covered the screen from 18 on; the mark says 18.5
        XCTAssertEqual(was?.last.jpeg, Data("home".utf8))
        XCTAssertEqual(was?.last.at, at(17))
        XCTAssertEqual(was?.earlier?.jpeg, Data("chess".utf8))
        // Straight from the other app: one picture is enough. Alfred's own are not remembered.
        var direct = RecentPictures()
        for s in 0..<9 { direct.add(Data("chess".utf8), at: at(Double(s))) }
        direct.add(Data("alfred".utf8), at: at(9))
        XCTAssertEqual(direct.before(at(9))?.last.at, at(8))
        XCTAssertNil(direct.before(at(9))?.earlier)
        // Only Alfred was ever seen.
        var none = RecentPictures()
        none.add(Data("alfred".utf8), at: at(5))
        XCTAssertNil(none.before(at(5)))
    }

    func testTheFolderKeepsAndForgets() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenLinkTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = ShareFolder(url: dir)
        XCTAssertNil(f.status)
        var s = ShareStatus(started: t0)
        s.before = at(3)
        f.write(s)
        XCTAssertEqual(f.status, s)
        for p in [ShareFolder.File.screen, .before, .earlier] { XCTAssertTrue(f.write(Data([1]), p)) }
        f.removePictures()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["share.json"])
        XCTAssertFalse(f.stopAsked)
        f.write(Data(), .stop)
        XCTAssertTrue(f.stopAsked)
        // The mark counts while the app keeps it fresh, not after the app died in front.
        XCTAssertNil(f.front(now: Date()))
        f.markFront(since: t0)
        XCTAssertEqual(f.front(now: Date()), t0)
        XCTAssertNil(f.front(now: Date().addingTimeInterval(5)))
    }
}
