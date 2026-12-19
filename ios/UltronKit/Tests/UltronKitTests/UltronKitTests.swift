import Foundation
import Testing
@testable import UltronKit

/// Test-only seed source (the app uses KeychainSeedProvider).
struct InMemorySeeds: SeedProvider {
    let seed: [UInt8]
    func withSeed<T>(reason: String, _ body: ([UInt8]) throws -> T) throws -> T { try body(seed) }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func increment() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

func now() -> UInt64 { UInt64(Date().timeIntervalSince1970) }

func makeKernel(_ seed: [UInt8], root: String = "/w", builtin: Bool = false) throws -> UltronKernel {
    try UltronKernel(configuration: KernelConfiguration(
        workspaceRoots: [root], trustedOwnerKeys: [try Ultron.publicKey(seed: seed).hex], builtinFileTools: builtin))
}

@Test func versionIsUltron() {
    #expect(Ultron.version.hasPrefix("ULTRON AI 4.1"))
}

@Test func toolsRunOnlyWithAPermitAndOnlyOnce() throws {
    let seed = try Ultron.generateSeed()
    let kernel = try makeKernel(seed)
    let calls = Counter()
    try kernel.registerTool("notes.read") { inv, _ in
        calls.increment()
        #expect(inv.action == .fileRead(path: "/w/a.txt"))
        return Data("note".utf8)
    }
    let action = Action.fileRead(path: "/w/a.txt")
    let token = try Ultron.issueToken(seed: seed, request: IssueRequest(
        subject: "jarvis", tool: "notes.read", action: action, ceiling: .t0, notBefore: now() - 5, expiresAt: now() + 60))
    let request = ExecuteRequest(subject: "jarvis", tool: "notes.read", action: action, token: token)
    #expect(try kernel.execute(request) == Data("note".utf8))
    #expect(throws: UltronError.denied(reason: "token_already_used")) { try kernel.execute(request) }
    #expect(throws: UltronError.denied(reason: "token_malformed")) {
        try kernel.execute(ExecuteRequest(subject: "jarvis", tool: "notes.read", action: action, token: "permit"))
    }
    #expect(throws: UltronError.denied(reason: "unknown_tool")) {
        try kernel.execute(ExecuteRequest(subject: "jarvis", tool: "messages.send", action: action, token: token))
    }
    #expect(throws: UltronError.alreadyExists) { try kernel.registerTool("notes.read") { _, _ in Data() } }
    #expect(calls.value == 1)
}

@Test func throwingToolsAreFailuresNotSuccess() throws {
    struct Offline: Error {}
    let seed = try Ultron.generateSeed()
    let kernel = try makeKernel(seed)
    try kernel.registerTool("cam.snap") { _, _ in throw Offline() }
    let action = Action.fileRead(path: "/w/x")
    let token = try Ultron.issueToken(seed: seed, request: IssueRequest(
        subject: "jarvis", tool: "cam.snap", action: action, ceiling: .t0, notBefore: now() - 5, expiresAt: now() + 60))
    do {
        try kernel.execute(ExecuteRequest(subject: "jarvis", tool: "cam.snap", action: action, token: token))
        Issue.record("a throwing tool must not succeed")
    } catch UltronError.toolFailed(let message) {
        #expect(message.contains("Offline"))
    }
}

@Test func ownerApprovalIssuesSingleUseScopedTokens() throws {
    let seed = try Ultron.generateSeed()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ultronkit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = try #require(canonicalFilePath(dir))
    let kernel = try makeKernel(seed, root: root, builtin: true)
    let path = root + "/memo.txt"
    let write = Action.fileWrite(path: path, mode: .createNew)
    let read = Action.fileRead(path: path)
    let tokens = try OwnerApproval(seeds: InMemorySeeds(seed: seed)).approve(
        [ApprovalItem(tool: "files.write", action: write, ceiling: .t1),
         ApprovalItem(tool: "files.read", action: read, ceiling: .t0)],
        reason: "Save and read back your memo")
    try kernel.execute(ExecuteRequest(subject: "jarvis", tool: "files.write", action: write, token: tokens[0]),
                       input: Data("buy milk".utf8))
    #expect(try kernel.execute(ExecuteRequest(subject: "jarvis", tool: "files.read", action: read, token: tokens[1]))
            == Data("buy milk".utf8))
    // The read token cannot be stretched to delete the file.
    #expect(throws: UltronError.denied(reason: "tool_mismatch")) {
        try kernel.execute(ExecuteRequest(subject: "jarvis", tool: "files.delete", action: .fileDelete(path: path),
                                          token: tokens[1]))
    }
}

@Test func classificationPreview() throws {
    let kernel = try makeKernel(try Ultron.generateSeed())
    let c = try kernel.classify(.fileRead(path: "/w/a.txt"))
    #expect(c.classified && c.tier == .t0)
    let ambiguous = try kernel.classify(.fileRead(path: "/w/../etc/passwd"))
    #expect(!ambiguous.classified)
}

@Test func chessFromAVisionReply() throws {
    let result = try ChessVision.solve(modelReply: "k7/8/2K5/8/8/8/8/7R w - - 0 1\n", maxMoves: 3)
    #expect(result.outcome == "mate" && result.moves == 2)
    #expect(result.spoken.hasPrefix("Forced mate in 2:"))
    #expect(throws: UltronError.self) { try ChessVision.solve(modelReply: "UNREADABLE") }
}

@Test func actionJSONMatchesTheKernel() throws {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let json = String(decoding: try e.encode(Action.fileWrite(path: "/a", mode: .append)), as: UTF8.self)
    #expect(json == #"{"kind":"file_write","mode":"append","path":"/a"}"#)
}

@Test func canonicalVectorsMatch() throws {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }
    let data = try Data(contentsOf: url.appendingPathComponent("testvectors/canonical_resources.json"))
    let root = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    for case let v as [String: Any] in root["valid"] as! [Any] {
        let resource = try JSONSerialization.data(withJSONObject: v["resource"]!)
        let bytes = try Ultron.canonicalResource(json: resource)
        #expect(bytes.map { String(format: "%02x", $0) }.joined() == v["canonical_hex"] as! String, "\(v["name"]!)")
    }
}

#if os(macOS)
/// `/var` is a symlink on macOS. A workspace given through it must fail
/// closed, and `canonicalFilePath` must give the form that works.
@Test func symlinkedPathsFailClosedAndCanonicalPathsWork() throws {
    let seed = try Ultron.generateSeed()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ultronkit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let canonical = try #require(canonicalFilePath(dir))
    #expect(canonical.hasPrefix("/private/"))
    let viaSymlink = dir.resolvingSymlinksInPath().path  // strips /private: goes through /var
    #expect(viaSymlink != canonical)
    let approval = OwnerApproval(seeds: InMemorySeeds(seed: seed))

    let bad = try makeKernel(seed, root: viaSymlink, builtin: true)
    let badWrite = Action.fileWrite(path: viaSymlink + "/a.txt", mode: .createNew)
    let badToken = try approval.approve([ApprovalItem(tool: "files.write", action: badWrite, ceiling: .t1)], reason: "t")[0]
    #expect(throws: UltronError.toolFailed("symlink in path refused")) {
        try bad.execute(ExecuteRequest(subject: "jarvis", tool: "files.write", action: badWrite, token: badToken),
                        input: Data("x".utf8))
    }

    let good = try makeKernel(seed, root: canonical, builtin: true)
    let write = Action.fileWrite(path: canonical + "/a.txt", mode: .createNew)
    let token = try approval.approve([ApprovalItem(tool: "files.write", action: write, ceiling: .t1)], reason: "t")[0]
    try good.execute(ExecuteRequest(subject: "jarvis", tool: "files.write", action: write, token: token),
                     input: Data("x".utf8))
    #expect(FileManager.default.contents(atPath: canonical + "/a.txt") == Data("x".utf8))
}
#endif
