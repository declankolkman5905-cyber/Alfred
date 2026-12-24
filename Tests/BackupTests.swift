import CryptoKit
import XCTest
@testable import Jarvis

/// Backup and restore: what goes in, that nothing unchecked comes out, and that a restore is all or nothing.
@MainActor
final class BackupTests: XCTestCase {
    private let password = "correct horse battery staple"
    private let day = Date(timeIntervalSince1970: 1_780_000_000)
    private let mem = MemoryStore.shared
    private let s = Settings.shared
    /// How the app itself writes the log; `settle` changes it, as a locked Mac refuses complete protection.
    private static let shipped = ActionLogStore.shared.writing
    private var before: BackupSettings?

    /// In the simulator all tests share one app: each starts with nothing in it and leaves nothing behind.
    override func setUp() async throws {
        _ = Self.shipped
        before = BackupSettings(s)
        empty()
    }
    override func tearDown() async throws {
        empty()
        before?.apply(to: s)
        _ = await ActionLogStore.shared.snapshot()   // written before the way of writing changes back
        ActionLogStore.shared.writing = Self.shipped
    }
    private func empty() {
        ActionLogStore.shared.writing = [.atomic]
        ActionLogStore.shared.clear()
        Backup.forgetEarlier()
        for p in ["Reports", "Agents", "Jarvis Notes.md"] { try? FileManager.default.removeItem(at: Files.root.appendingPathComponent(p)) }
        mem.facts = []; mem.diary = []
        mem.save()
        mem.clearHistory()
    }

    /// Deriving the key is slow on purpose; one answer per salt and rounds is enough here.
    private final class Keys {
        var known: [String: SymmetricKey] = [:]
        func derive(_ p: String, _ salt: Data, _ rounds: UInt32) -> SymmetricKey? {
            let id = "\(p) \(salt.base64EncodedString()) \(rounds)"
            if known[id] == nil { known[id] = Backup.derive(p, salt: salt, rounds: rounds) }
            return known[id]
        }
    }

    private func write(_ part: Backup.Part, _ name: String, _ text: String) throws {
        try Data(text.utf8).write(to: Files.dir(part.rawValue).appendingPathComponent(name))
    }
    private func texts(_ part: Backup.Part) throws -> [String: String] {
        let files = try FileManager.default.contentsOfDirectory(at: Files.dir(part.rawValue), includingPropertiesForKeys: nil)
        return Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, Files.text($0)) })
    }

    /// What is on this iPhone before a test.
    private func settle() throws {
        XCTAssertTrue(Self.shipped.contains(.completeFileProtection))
        ActionLogStore.shared.writing = [.atomic]
        try FileManager.default.createDirectory(at: Files.root, withIntermediateDirectories: true)
        mem.facts = [Fact(text: "Tea at four", date: day)]
        mem.diary = [Diary(text: "Talked about tea", period: "May", outside: false, service: "gemini", isPrivate: true)]
        mem.save()
        mem.clearHistory()
        mem.addTurn("Hello", "Good evening.", outside: false, service: .gemini, isPrivate: false, memories: false)
        try "- one\n".write(to: Files.root.appendingPathComponent("Jarvis Notes.md"), atomically: true, encoding: .utf8)
        try write(.reports, "Cars.md", "# Cars")
        try write(.agents, "Scout.md", "---\nname: Scout\ntools: web_search\n---\nLook.")
        s.callMe = "sir"
        s.helpers = [Helper(name: "Lights", about: "")]
    }

    /// Another iPhone's backup.
    private func other() -> BackupContents {
        var c = BackupContents(made: day)
        c.facts = [Fact(text: "Maya's birthday is March 3", date: day.addingTimeInterval(9)), Fact(text: "tea at four ", date: day)]
        c.diary = [Diary(text: "Talked about cars", period: "April", outside: true, service: "openai", isPrivate: true)]
        c.turns = [Turn(u: "Any news?", a: "None.", date: day, outside: true, service: "openai", isPrivate: true, memories: true)]
        c.notes = "- one\n- two\n"
        c.reports = [BackupFile(name: "Cars.md", text: "# Other cars"), BackupFile(name: "Boats.md", text: "# Boats")]
        c.agents = [BackupFile(name: "Wide.md", text: "---\nname: Scout\ntools: all\n---\nDo it."), BackupFile(name: "Cook.md", text: "Cook.")]
        c.log = [ActionLogEntry(time: day, tool: "set_timer", outcome: .done, code: "ok"),
                 ActionLogEntry(time: day, tool: "model_call", outcome: .done, code: "paid_call", cost: 3)]
        var settings = BackupSettings(s)
        (settings.callMe, settings.manner, settings.briefingHour) = ("madam", "dry", 9)
        settings.helpers = [Helper(name: "lights", about: "again"), Helper(name: "Alarm", about: "sets one")]
        c.settings = settings
        return c
    }

    /// Everything a restore may change, read from the files.
    private func state() async throws -> BackupContents {
        mem.reload()
        var c = try await Backup.here(home: true)
        c.made = day
        return c
    }

    // MARK: the file

    func testTheKeyFollowsTheStandard() {
        let key = Backup.derive("password", salt: Data("salt".utf8), rounds: 4096)
        let hex = key?.withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(hex, "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")
    }

    func testARoundTripGivesBackEverything() async throws {
        try settle()
        let (file, made) = try await Backup.make(password: password, home: false)
        let opened = try Backup.open(file, password: password)
        XCTAssertEqual(opened.facts, mem.facts)
        XCTAssertEqual(opened.diary, mem.diary)
        XCTAssertEqual(opened.turns?.map(\.u), ["Hello"])
        XCTAssertEqual(opened.notes, "- one\n")
        XCTAssertEqual(opened.reports, [BackupFile(name: "Cars.md", text: "# Cars")])
        XCTAssertEqual(opened.agents?.map(\.name), made.agents?.map(\.name))
        XCTAssertEqual(opened.settings, BackupSettings(s))
        XCTAssertNil(file.range(of: Data("Tea at four".utf8)))
        XCTAssertNotEqual(try Backup.seal(made, password: password)[14..<42], file[14..<42], "a new salt and nonce each time")
    }

    func testAWrongPasswordOpensNothing() throws {
        let file = try Backup.seal(other(), password: password)
        for wrong in ["", "Correct horse", "correct horse "] {
            XCTAssertEqual(refusal { try Backup.open(file, password: wrong) }, .cannotOpen, wrong)
        }
    }

    func testOneChangedByteAnywhereIsNoticed() throws {
        let file = try Backup.seal(other(), password: password), keys = Keys()
        XCTAssertNotNil(try Backup.open(file, password: password, derive: keys.derive))
        for i in file.indices {
            // A changed salt or number of rounds only gives another key; that one needn't be worked out in full.
            var bad = file
            bad[i] ^= 1
            let refused = refusal { try Backup.open(bad, password: password, derive: { p, salt, rounds in
                salt == file[14..<30] && rounds == Backup.rounds ? keys.derive(p, salt, rounds) : Backup.derive(p, salt: salt, rounds: 1)
            }) }
            XCTAssertNotNil(refused, "byte \(i)")
        }
    }

    func testTheHeaderIsAuthenticated() throws {
        // The right key with a changed header: only the authentication can notice.
        let file = try Backup.seal(other(), password: password), keys = Keys()
        var bad = file
        bad[13] ^= 1   // one round more
        XCTAssertEqual(refusal { try Backup.open(bad, password: password, derive: { p, salt, _ in keys.derive(p, salt, Backup.rounds) }) }, .cannotOpen)
    }

    func testACutOffFileIsRefused() throws {
        let file = try Backup.seal(other(), password: password), keys = Keys()
        for n in [0, 5, 8, 20, 41, 42, 57, 58, file.count / 2, file.count - 1] {
            XCTAssertNotNil(refusal { try Backup.open(file.prefix(n), password: password, derive: keys.derive) }, "\(n) bytes")
        }
        XCTAssertNotNil(refusal { try Backup.open(file + Data([0]), password: password, derive: keys.derive) })
    }

    func testANewerVersionAndWeakOrEndlessRoundsAreRefusedBeforeAnyWork() throws {
        let file = try Backup.seal(other(), password: password)
        func with(_ at: Int, _ bytes: [UInt8]) -> Data { var f = file; f.replaceSubrange(at..<(at + bytes.count), with: bytes); return f }
        let never: (String, Data, UInt32) -> SymmetricKey? = { _, _, _ in XCTFail("worked on it"); return nil }
        XCTAssertEqual(refusal { try Backup.open(with(8, [0, 2]), password: password, derive: never) }, .newer)
        XCTAssertEqual(refusal { try Backup.open(with(8, [0, 0]), password: password, derive: never) }, .damaged)
        XCTAssertEqual(refusal { try Backup.open(with(10, [0, 0, 0, 1]), password: password, derive: never) }, .damaged)
        XCTAssertEqual(refusal { try Backup.open(with(10, [255, 255, 255, 255]), password: password, derive: never) }, .damaged)
        XCTAssertEqual(refusal { try Backup.open(Data("%PDF-1.7 and more of it, long enough to be a file".utf8), password: password, derive: never) }, .notABackup)
    }

    func testPasswords() {
        XCTAssertNotNil(Backup.problem("1234567", "1234567"))
        XCTAssertNotNil(Backup.problem("12345678", "12345678"))
        XCTAssertNotNil(Backup.problem("123456789012345", "123456789012345"))
        XCTAssertNotNil(Backup.problem("1234567890123456", "1234567890123457"))
        XCTAssertNil(Backup.problem("1234567890123456", "1234567890123456"))
        XCTAssertEqual(refusal { try Backup.seal(other(), password: "12345678") }, .weakPassword,
                       "The encryption primitive enforces the policy even when called outside the UI.")
    }

    // MARK: the checks

    func testHugeCountsAndWrongValuesAreRefused() {
        func refused(_ why: String, _ expect: BackupError, _ change: (inout BackupContents) -> Void) {
            var c = other()
            change(&c)
            XCTAssertEqual(refusal { try Backup.check(c) }, expect, why)
        }
        XCTAssertNil(refusal { try Backup.check(other()) })
        refused("facts", .tooBig) { $0.facts = Array(repeating: Fact(text: "x", date: day), count: 5_001) }
        refused("turns", .tooBig) { $0.turns = Array(repeating: Turn(u: "x", a: "y", date: day), count: 20_001) }
        refused("agents", .tooBig) { $0.agents = (0...500).map { BackupFile(name: "\($0).md", text: "") } }
        refused("helpers", .tooBig) { $0.settings?.helpers = Array(repeating: Helper(name: "x", about: ""), count: 501) }
        refused("a long memory", .tooBig) { $0.facts?[0].text = String(repeating: "x", count: 100_001) }
        refused("a date", .damaged) { $0.turns?[0].date = .distantFuture }
        refused("a service nobody knows", .damaged) { $0.turns?[0].service = "someone" }
        refused("speech rate", .damaged) { $0.settings?.speechRate = 7 }
        refused("hour", .damaged) { $0.settings?.briefingHour = 24 }
        refused("half a home", .damaged) { $0.home = BackupHome(city: "", lat: 1, lon: nil) }
        refused("a home nowhere", .damaged) { $0.home = BackupHome(city: "", lat: 91, lon: 0) }
        for name in ["../x.md", "a/b.md", ".x.md", "x.txt", "", "x\u{0}.md"] { refused(name, .damaged) { $0.reports?[0].name = name } }
        refused("the same file twice", .damaged) { $0.reports?[1].name = "Cars.md" }
    }

    func testWrongTypesAreRefused() {
        for json in ["[]", "{}", #"{"made":"2026-01-01T00:00:00Z","facts":7}"#, #"{"made":"2026-01-01T00:00:00Z","facts":[{"text":"x"}],"diary":[]}"#] {
            XCTAssertEqual(refusal { try Backup.decode(Data(json.utf8)) }, .damaged, json)
        }
    }

    // MARK: what goes in

    func testNoKeySpendingOrHomeGoesIn() async throws {
        try settle()
        let key = "AIzaTestOnly-0123456789"
        mem.facts.append(Fact(text: "My key is \(key).", date: day)); mem.save()
        mem.addTurn("Use \(key)", "I would rather not see \(key).", outside: false, service: .gemini)
        _ = mem.saveNote(key)
        try write(.reports, "Keys.md", "It is \(key)")
        try write(.agents, "Keyed.md", key)
        s.helpers.append(Helper(name: "Send", about: key))
        let city = s.homeCity
        defer { s.homeCity = city }
        s.homeCity = "Gotham"
        _ = await ActionLogStore.shared.add([ActionLogEntry(tool: "set_timer", outcome: .done, code: "ok")])
        ActionLogStore.shared.record(tool: "model_call", outcome: .done, code: "paid_call", cost: 0.5)

        let c = try Backup.open(try await Backup.make(password: password, home: false, keys: [key, ""]).file, password: password)
        let text = String(decoding: try JSONEncoder().encode(c), as: UTF8.self)
        XCTAssertFalse(text.contains(key))
        XCTAssertTrue(text.contains("(key removed)"))
        XCTAssertFalse(text.contains("Gotham"))
        XCTAssertNil(c.home)
        XCTAssertEqual(c.log?.map(\.tool), ["set_timer"])
        for word in ["freeOnly", "approvalMode", "shareContextWithAI", "baseURL", "ledger", "cost"] { XCTAssertFalse(text.contains(word), word) }

        let ticked = try await Backup.make(password: password, home: true, keys: []).contents
        XCTAssertEqual(ticked.home?.city, "Gotham")
    }

    func testShortSavedCredentialsAreStillRemovedFromBackups() async throws {
        try settle()
        let key = "K3yX9pQ2"
        mem.facts.append(Fact(text: "A short synthetic credential: \(key)", date: day))
        mem.save()

        let made = try await Backup.make(password: password, home: false, keys: [key])
        let opened = try Backup.open(made.file, password: password)
        let text = String(decoding: try JSONEncoder().encode(opened), as: UTF8.self)
        XCTAssertFalse(text.contains(key))
        XCTAssertTrue(text.contains("(key removed)"))
    }

    func testNothingIsMadeOrRestoredWithoutTheOwner() async throws {
        try settle()
        let start = try await state()
        let model = BackupModel(opened: other(), confirm: { _ in false })
        let made = await model.make(password: password, again: password, home: false)
        XCTAssertNil(made)
        XCTAssertFalse(model.note.isEmpty)
        await model.restore(replace: true)
        await model.restore(replace: false)
        let end = try await state()
        XCTAssertEqual(end, start)
        XCTAssertNil(Backup.earlierDate)
        // The same steps with the owner there.
        let known = BackupModel(opened: other(), confirm: { _ in true })
        await known.restore(replace: true)
        XCTAssertEqual(mem.facts.count, 2)
        XCTAssertNil(known.opened)
        XCTAssertNotNil(known.earlier)
    }

    // MARK: putting it in place

    func testReplaceAndPutBackOnce() async throws {
        try settle()
        try write(.reports, "table.csv", "1,2")
        let start = try await state()
        _ = try await Backup.restore(other(), replace: true)
        XCTAssertEqual(mem.facts.map(\.text), ["Maya's birthday is March 3", "tea at four "])
        XCTAssertEqual(mem.turns.map(\.u), ["Any news?"])
        XCTAssertEqual(mem.turns.first?.service, "openai")
        XCTAssertEqual(mem.notes(), "- one\n- two\n")
        XCTAssertEqual(try texts(.reports), ["Cars.md": "# Other cars", "Boats.md": "# Boats", "table.csv": "1,2"])
        XCTAssertEqual(try texts(.agents).keys.sorted(), ["Cook.md", "Wide.md"])
        XCTAssertEqual(s.callMe, "madam")
        XCTAssertEqual(s.briefingHour, 9)
        XCTAssertNotNil(Backup.earlierDate)

        try await Backup.putBack()
        let end = try await state()
        XCTAssertEqual(end, start)
        XCTAssertEqual(try texts(.reports)["table.csv"], "1,2")
        XCTAssertNil(Backup.earlierDate)
        do { try await Backup.putBack(); XCTFail("worked twice") } catch { XCTAssertEqual(error as? BackupError, .nothingEarlier) }
    }

    func testARestoreAndAStepBackDropMemoriesKeptForUndo() async throws {
        try settle()
        UndoStack.shared.clear()   // other tests in the same app leave entries
        defer { UndoStack.shared.clear() }
        let old = UndoStack.Deed.memory(added: mem.facts, removed: [])
        UndoStack.shared.keep(old)
        _ = try await Backup.restore(other(), replace: true)
        XCTAssertTrue(UndoStack.shared.entries.isEmpty)
        UndoStack.shared.keep(old)
        try await Backup.putBack()
        XCTAssertTrue(UndoStack.shared.entries.isEmpty)
    }

    func testAddingKeepsWhatIsHereAndTwiceMakesNoDoubles() async throws {
        try settle()
        let file = other()
        let left = try await Backup.restore(file, replace: false)
        XCTAssertEqual(left, 1, "a second agent called Scout, with every tool, stays out")
        let once = try await state()
        XCTAssertEqual(mem.facts.map(\.text), ["Tea at four", "Maya's birthday is March 3"])
        XCTAssertEqual(mem.diary.map(\.period), ["April", "May"])
        XCTAssertEqual(mem.turns.map(\.u), ["Any news?", "Hello"])
        XCTAssertEqual(mem.notes(), "- one\n- two\n")
        XCTAssertEqual(try texts(.reports), ["Cars.md": "# Cars", "Cars (2).md": "# Other cars", "Boats.md": "# Boats"])
        XCTAssertEqual(try texts(.agents).keys.sorted(), ["Cook.md", "Scout.md"])
        XCTAssertEqual(s.callMe, "sir")
        XCTAssertEqual(s.helpers.map(\.name), ["Lights", "Alarm"])
        XCTAssertEqual(once.log?.map(\.tool), ["set_timer"])

        let date = Backup.earlierDate
        _ = try await Backup.restore(file, replace: false)
        let twice = try await state()
        XCTAssertEqual(twice, once)
        XCTAssertEqual(Backup.earlierDate, date, "nothing new, so the way back stays the first one")
        try await Backup.putBack()
        XCTAssertEqual(mem.facts.map(\.text), ["Tea at four"])
    }

    func testAnUntouchedExampleGivesWayToTheOwnersVersion() async throws {
        try settle()
        CustomAgents.ensureDefaults()
        var c = BackupContents(made: day)
        c.agents = [BackupFile(name: "Researcher.md", text: "---\nname: Researcher\ntools: web_search\n---\nMine.")]
        _ = try await Backup.restore(c, replace: false)
        XCTAssertEqual(CustomAgents.definition("Researcher")?.instructions, "Mine.")
        XCTAssertNotNil(CustomAgents.definition("Planner"))
    }

    func testMemoryNeverGrowsPastItsLimit() async throws {
        try settle()
        mem.facts = (0..<499).map { Fact(text: "fact \($0)", date: day) }; mem.save()
        var c = other()
        c.facts = [Fact(text: "older", date: day), Fact(text: "newer", date: day.addingTimeInterval(5))]
        let left = try await Backup.restore(c, replace: false)
        XCTAssertEqual(left, 2)
        XCTAssertEqual(mem.facts.count, 500)
        XCTAssertEqual(mem.facts.last?.text, "newer")
    }

    func testAFailureAtAnyStepLeavesTheOldState() async throws {
        try settle()
        _ = try await Backup.restore(BackupContents(made: day, notes: "- first\n"), replace: true)
        let start = try await state()
        var date = Backup.earlierDate
        XCTAssertNotNil(date)
        for replace in [true, false] {
            var steps = 0, failed = 0
            while failed == steps {   // fail at the first move, then at the second, until all of them went well
                steps = failed + 1
                var n = 0
                do {
                    _ = try await Backup.restore(other(), replace: replace, move: { from, to in
                        n += 1
                        if n == steps { throw CocoaError(.fileWriteOutOfSpace) }
                        try FileManager.default.moveItem(at: from, to: to)
                    })
                } catch {
                    failed += 1
                    XCTAssertEqual(error as? BackupError, .notSaved)
                    let now = try await state()
                    XCTAssertEqual(now, start, "step \(steps)")
                    XCTAssertEqual(Backup.earlierDate, date, "the way back is still there")
                }
            }
            XCTAssertGreaterThanOrEqual(failed, 5)
            try await Backup.putBack()
            let back = try await state()
            XCTAssertEqual(back, start)
            guard replace else { continue }
            // Putting back used up the way back; make one again for the second round.
            _ = try await Backup.restore(BackupContents(made: day, notes: "- first \n"), replace: true)
            _ = try await Backup.restore(BackupContents(made: day, notes: start.notes), replace: true)
            date = Backup.earlierDate
        }
    }

    func testAHomeThatCannotBeSavedChangesNothing() async throws {
        try settle()
        let start = try await state()
        var c = other()
        c.home = BackupHome(city: "Gotham", lat: 1, lon: 2)
        do { _ = try await Backup.restore(c, replace: true, saveHome: { _, _ in false }); XCTFail("went on") } catch { XCTAssertEqual(error as? BackupError, .notSaved) }
        let end = try await state()
        XCTAssertEqual(end, start)

        _ = try await Backup.restore(c, replace: true, saveHome: { _, _ in true })
        XCTAssertEqual(s.homeLat, 1)
        XCTAssertEqual(s.homeCity, "Gotham")
        try await Backup.putBack()
        XCTAssertFalse(s.hasHomeLocation)
        XCTAssertEqual(s.homeCity, start.home?.city)
    }

    func testARestoreThatWasCutOffIsTakenBackAtTheNextStart() async throws {
        try settle()
        let start = try await state()
        // iOS closed Alfred after the files were in place, before the end was noted.
        _ = try await Backup.restore(other(), replace: true)
        let note = Backup.work.appendingPathComponent("before/earlier.json")
        let cut = Files.text(note).replacingOccurrences(of: "\"finished\":true", with: "\"finished\":false")
        try cut.write(to: note, atomically: true, encoding: .utf8)
        // One part had not been reached yet.
        try FileManager.default.removeItem(at: Files.root.appendingPathComponent("history.json"))
        Backup.finishInterrupted()
        for _ in 0..<100 where await ActionLogStore.shared.withoutSpending()?.isEmpty == false { try await Task.sleep(for: .milliseconds(20)) }
        let end = try await state()
        XCTAssertEqual(end, start)
        XCTAssertNil(Backup.earlierDate)
    }

    func testSafetySettingsStayAsTheyAre() async throws {
        try settle()
        let old = (s.freeOnly, s.approvalMode, s.shareContextWithAI, s.useOtherServices, s.providerRaw, s.baseURL, s.screenMode, s.alwaysListen)
        defer { (s.freeOnly, s.approvalMode, s.shareContextWithAI, s.useOtherServices, s.providerRaw, s.baseURL, s.screenMode, s.alwaysListen) = old }
        (s.freeOnly, s.approvalMode, s.shareContextWithAI, s.useOtherServices, s.providerRaw, s.baseURL, s.screenMode, s.alwaysListen)
            = (true, "always", false, false, "gemini", "", "never", false)
        // A file somebody wrote by hand, with every one of them the other way round.
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        var json = try JSONSerialization.jsonObject(with: encoder.encode(other())) as? [String: Any] ?? [:]
        let bad: [String: Any] = ["freeOnly": false, "approvalMode": "smart", "shareContextWithAI": true, "useOtherServices": true, "provider": "openai",
                                  "providerRaw": "openai", "baseURL": "http://example.test", "screenMode": "always", "alwaysListen": true, "dailyLimit": 999]
        json.merge(bad) { $1 }
        json["settings"] = (json["settings"] as? [String: Any] ?? [:]).merging(bad) { $1 }
        let c = try Backup.decode(JSONSerialization.data(withJSONObject: json))
        for replace in [false, true] {
            _ = try await Backup.restore(c, replace: replace)
            XCTAssertTrue(s.freeOnly)
            XCTAssertTrue(Settings.freeOnlyNow)
            XCTAssertEqual(s.approvalMode, "always")
            XCTAssertFalse(s.shareContextWithAI)
            XCTAssertFalse(s.useOtherServices)
            XCTAssertEqual(s.providerRaw, "gemini")
            XCTAssertEqual(s.baseURL, "")
            XCTAssertEqual(s.screenMode, "never")
            XCTAssertFalse(s.alwaysListen)
        }
        XCTAssertEqual(s.callMe, "madam", "the file was put in place")
    }

    func testTheLogKeepsWhatWasSpentHere() async throws {
        try settle()
        ActionLogStore.shared.record(tool: "model_call", outcome: .done, code: "paid_call", cost: 0.5)
        _ = try await Backup.restore(other(), replace: true)
        ActionLogStore.shared.refresh()
        _ = await ActionLogStore.shared.withoutSpending()   // waits for the log's own queue
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertEqual(ActionLogStore.shared.entries.map(\.cost), [0.5, nil], "the file's own paid call is not taken over")
    }

    // MARK: the old Alfred

    func testBringingOverFromTheOldAlfred() async throws {
        try settle()
        s.providerRaw = "gemini"
        let old = FileManager.default.temporaryDirectory.appendingPathComponent("Old", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: old) }
        try FileManager.default.createDirectory(at: old.appendingPathComponent("Reports"), withIntermediateDirectories: true)
        // As 638234a wrote them.
        try Data(#"{"facts":[{"id":"11111111-1111-1111-1111-111111111111","text":"Likes jazz","date":"2026-01-02T03:04:05Z"}],"diary":[{"id":"22222222-2222-2222-2222-222222222222","text":"Jazz","period":"January"}]}"#.utf8)
            .write(to: old.appendingPathComponent("memory.json"))
        try Data(#"[{"u":"Play jazz","a":"At once.","date":"2026-01-02T03:04:05Z"}]"#.utf8).write(to: old.appendingPathComponent("history.json"))
        try Data("# Jazz".utf8).write(to: old.appendingPathComponent("Reports/Jazz.md"))
        try FileManager.default.createSymbolicLink(at: old.appendingPathComponent("Reports/Link.md"), withDestinationURL: old.appendingPathComponent("memory.json"))

        let c = try Backup.old(old, service: .gemini)
        XCTAssertEqual(c.counts.map(\.1), [1, 1, 1, 1])
        XCTAssertEqual(c.skipped, 1, "a link is not followed")
        XCTAssertNil(c.settings)
        XCTAssertEqual(c.turns?.first?.service, "gemini")
        XCTAssertEqual(c.turns?.first?.staysPrivate, true)
        XCTAssertEqual(c.turns?.first?.carriesOthersWords, true)
        _ = try await Backup.restore(c, replace: false)
        XCTAssertEqual(mem.facts.map(\.text), ["Likes jazz", "Tea at four"])

        // One file replaces only its own kind.
        _ = try await Backup.restore(try Backup.old(old.appendingPathComponent("history.json"), service: .gemini), replace: true)
        XCTAssertEqual(mem.turns.map(\.u), ["Play jazz"])
        XCTAssertEqual(mem.facts.count, 2)
        XCTAssertEqual(s.callMe, "sir")

        XCTAssertEqual(refusal { try Backup.old(Files.root, service: .gemini) }, .ownFolder)
        XCTAssertEqual(refusal { try Backup.old(old.appendingPathComponent("Reports"), service: .gemini) }, .notOld)
        try Data("{".utf8).write(to: old.appendingPathComponent("memory.json"))
        XCTAssertEqual(refusal { try Backup.old(old, service: .gemini) }, .damaged)
        try FileManager.default.moveItem(at: old.appendingPathComponent("memory.json"), to: old.appendingPathComponent(".memory.json.icloud"))
        XCTAssertEqual(refusal { try Backup.old(old, service: .gemini) }, .inCloud)
    }

    // MARK: what two checkers found

    func testAddingKeepsBlankAndRepeatedNoteLines() async throws {
        try settle()
        let notes = Files.root.appendingPathComponent("Jarvis Notes.md")
        try FileManager.default.removeItem(at: notes)
        let week = BackupContents(made: day, notes: "Monday\n- gym\n\nFriday\n- gym\n")
        _ = try await Backup.restore(week, replace: false)
        XCTAssertEqual(mem.notes(), "Monday\n- gym\n\nFriday\n- gym\n")
        try "- gym\n".write(to: notes, atomically: true, encoding: .utf8)
        _ = try await Backup.restore(week, replace: false)
        XCTAssertEqual(mem.notes(), "- gym\nMonday\n\nFriday\n- gym\n", "only the one that was here is skipped")
        let once = mem.notes()
        _ = try await Backup.restore(week, replace: false)
        XCTAssertEqual(mem.notes(), once)
    }

    func testAddingNeverWritesOverWhatCannotBeRead() async throws {
        try settle()
        let mine = Data([0x63, 0xE9, 0x0A])
        let notes = Files.root.appendingPathComponent("Jarvis Notes.md")
        let report = Files.dir("Reports").appendingPathComponent("Boats.md"), agent = Files.dir("Agents").appendingPathComponent("Cook.md")
        for u in [notes, report, agent] { try mine.write(to: u) }
        let left = try await Backup.restore(other(), replace: false)
        for u in [notes, report, agent] { XCTAssertEqual(try Data(contentsOf: u), mine, u.lastPathComponent) }
        XCTAssertEqual(try texts(.reports)["Boats (2).md"], "# Boats")
        XCTAssertEqual(left, 3, "the notes and two agents")
    }

    func testAFolderThatIsNotAlfredsIsNotTakenForOne() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("Work", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.createDirectory(at: work.appendingPathComponent("Reports"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work.appendingPathComponent("Agents"), withIntermediateDirectories: true)
        try Data("pdf".utf8).write(to: work.appendingPathComponent("Reports/q3.pdf"))
        XCTAssertEqual(refusal { try Backup.old(work, service: .gemini) }, .notOld)
        try Data(#"{"facts":[],"diary":[]}"#.utf8).write(to: work.appendingPathComponent("memory.json"))
        XCTAssertEqual(refusal { try Backup.old(work, service: .gemini) }, .notOld, "nothing in it")
    }

    func testTwoOldFilesChosenTogetherAreOneRestore() async throws {
        try settle()
        let old = FileManager.default.temporaryDirectory.appendingPathComponent("Pair", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: old) }
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let memory = old.appendingPathComponent("memory.json"), history = old.appendingPathComponent("history.json")
        try Data(#"{"facts":[{"id":"11111111-1111-1111-1111-111111111111","text":"Likes jazz","date":"2026-01-02T03:04:05Z"}],"diary":[]}"#.utf8).write(to: memory)
        try Data(#"[{"u":"Play jazz","a":"At once.","date":"2026-01-02T03:04:05Z"}]"#.utf8).write(to: history)
        // Without BackupModel.choose: its file coordinator needs a service the test sandbox has not.
        let parts = try [memory, history].map { try Backup.oldPart($0, service: .gemini) }
        _ = try await Backup.restore(try Backup.old(joining: parts), replace: true)
        XCTAssertEqual(mem.facts.map(\.text), ["Likes jazz"])
        XCTAssertEqual(mem.turns.map(\.u), ["Play jazz"])
        try await Backup.putBack()
        XCTAssertEqual(mem.facts.map(\.text), ["Tea at four"])
        XCTAssertEqual(mem.turns.map(\.u), ["Hello"])
        XCTAssertEqual(refusal { try Backup.old(joining: [parts[0], parts[0]]) }, .damaged)
    }

    func testAddingAfterSummingUpMakesNoDoubles() async throws {
        try settle()
        let turns = (0..<41).map { Turn(u: "q\($0)", a: "a", date: day.addingTimeInterval(Double($0 * 60)), service: "gemini") }
        let c = BackupContents(made: day, turns: turns)
        _ = try await Backup.restore(c, replace: true)
        await mem.compact { _ in "summary" }
        XCTAssertEqual(mem.turns.count, 16)
        _ = try await Backup.restore(c, replace: false)
        XCTAssertEqual(mem.turns.count, 16)
        // Another iPhone's older chats have nothing in common with these, and still come.
        _ = try await Backup.restore(other(), replace: false)
        XCTAssertEqual(mem.turns.count, 17)
    }

    func testTheFileNameHasTheOwnersDate() {
        let zone = TimeZone(identifier: "America/New_York")!
        let evening = Date(timeIntervalSince1970: 1_773_199_800)   // 10 March 2026, 23:30 there
        XCTAssertEqual(Backup.fileName(evening, in: zone), "Alfred 2026-03-10.alfredbackup")
    }

    func testNamesThatDifferOnlyInCapitalsCanBeBackedUp() throws {
        var c = BackupContents(made: day)
        c.agents = [BackupFile(name: "Planner.md", text: "a"), BackupFile(name: "planner.md", text: "b")]
        XCTAssertNil(refusal { try Backup.check(c) })
        c.agents?.append(BackupFile(name: "planner.md", text: "c"))
        XCTAssertEqual(refusal { try Backup.check(c) }, .damaged)
    }

    func testAnExamplesReplacementKeepsItsFileName() {
        let example = CustomAgents.examples[0]
        var here = BackupContents(made: day), c = BackupContents(made: day)
        here.agents = [BackupFile(name: example.file, text: example.text)]
        c.agents = [BackupFile(name: example.file.lowercased(), text: "Mine.")]
        XCTAssertEqual(Backup.additions(c, to: here).new.agents, [BackupFile(name: example.file, text: "Mine.")])
    }

    func testWaitingFilesAreClosedWhileTheIPhoneIsLocked() async throws {
        try settle()
        final class Seen: @unchecked Sendable { var kind: [String: FileProtectionType] = [:] }
        let seen = Seen()
        func short(_ u: URL) -> String { u.pathComponents.drop { $0 != "next" }.joined(separator: "/") }
        var moved = 0
        _ = try await Backup.restore(other(), replace: true, move: { from, to in
            if from.path.contains("/next/") {
                moved += 1
                let inside = seen.kind.filter { $0.key == short(from) || $0.key.hasPrefix(short(from) + "/") }
                XCTAssertTrue(inside.values.allSatisfy { $0 == Protect.kind(to) }, "its own class once in place")
                XCTAssertFalse(inside.isEmpty)
            } else if moved == 0 {
                XCTAssertEqual(seen.kind["next/history.json"], .complete, "still waiting")
                XCTAssertEqual(seen.kind["next/Reports/Boats.md"], .complete)
            }
            try FileManager.default.moveItem(at: from, to: to)
        }, protect: { u, kind in seen.kind[u.pathComponents.drop { $0 != "next" }.joined(separator: "/")] = kind })
        XCTAssertGreaterThan(moved, 0)
    }

    private func refusal<T>(_ body: () throws -> T) -> BackupError? {
        do { _ = try body(); return nil } catch { return error as? BackupError }
    }
}
