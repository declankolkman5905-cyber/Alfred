import Foundation
import Testing
@testable import UltronKit

private struct ConsentCountingSeeds: SeedProvider {
    let seed: [UInt8]
    let prompts: Counter

    func withSeed<T>(reason: String, _ body: ([UInt8]) throws -> T) throws -> T {
        prompts.increment()
        return try body(seed)
    }
}

@Test func preparingAnActionDoesNotAskForConsentOrRunTheTool() throws {
    let seed = try Ultron.generateSeed()
    let kernel = try makeKernel(seed)
    let calls = Counter()
    try kernel.registerTool("notes.write") { _, _ in
        calls.increment()
        return Data("written".utf8)
    }

    let proposal = Proposal(
        tool: "notes.write",
        action: .fileWrite(path: "/w/new-note.txt", mode: .createNew)
    )
    let prepared = try kernel.prepare(proposal)

    #expect(prepared.state == .prepared)
    #expect(prepared.classification.classified)
    #expect(prepared.classification.tier == .t1)
    #expect(prepared.summary.contains("/w/new-note.txt"))
    #expect(calls.value == 0)
}

@Test func executeRequiresSeparateOwnerConfirmationAndRunsOnlyOnce() throws {
    let seed = try Ultron.generateSeed()
    let kernel = try makeKernel(seed)
    let calls = Counter()
    try kernel.registerTool("notes.write") { _, input in
        calls.increment()
        return input
    }

    let prepared = try kernel.prepare(Proposal(
        tool: "notes.write",
        action: .fileWrite(path: "/w/new-note.txt", mode: .createNew)
    ))
    let promptCounter = Counter()
    let owner = OwnerApproval(seeds: ConsentCountingSeeds(seed: seed, prompts: promptCounter))
    let unavailableOwner = OwnerApproval(seeds: NoOwner())

    #expect(calls.value == 0)
    #expect(promptCounter.value == 0)
    #expect(throws: UltronError.denied(reason: "owner_not_authenticated")) {
        try prepared.confirmExecution(using: unavailableOwner, reason: "Create this note")
    }
    #expect(prepared.state == .prepared)
    #expect(calls.value == 0)
    #expect(promptCounter.value == 0)
    #expect(try prepared.confirmExecution(using: owner, reason: "Create this note", input: Data("hello".utf8))
            == Data("hello".utf8))
    #expect(prepared.state == .completed)
    #expect(calls.value == 1)
    #expect(promptCounter.value == 1)
    #expect(throws: UltronError.denied(reason: "consent_not_pending")) {
        try prepared.confirmExecution(using: owner, reason: "Run it again")
    }
    #expect(calls.value == 1)
}

@Test func cancelledPreparedActionCannotBeExecuted() throws {
    let seed = try Ultron.generateSeed()
    let kernel = try makeKernel(seed)
    let calls = Counter()
    try kernel.registerTool("notes.delete") { _, _ in
        calls.increment()
        return Data()
    }
    let prepared = try kernel.prepare(Proposal(
        tool: "notes.delete",
        action: .fileDelete(path: "/w/old-note.txt")
    ))
    let promptCounter = Counter()
    let owner = OwnerApproval(seeds: ConsentCountingSeeds(seed: seed, prompts: promptCounter))

    #expect(prepared.cancel())
    #expect(prepared.state == .cancelled)
    #expect(!prepared.cancel())
    #expect(throws: UltronError.denied(reason: "consent_not_pending")) {
        try prepared.confirmExecution(using: owner, reason: "Delete this note")
    }
    #expect(calls.value == 0)
    #expect(promptCounter.value == 0)
}

@Test func readConsentIsSeparateAndLimitedToT0FileReads() throws {
    let seed = try Ultron.generateSeed()
    let kernel = try makeKernel(seed)
    let reads = Counter()
    try kernel.registerTool("notes.read") { _, _ in
        reads.increment()
        return Data("private note".utf8)
    }
    let prepared = try kernel.prepare(Proposal(
        tool: "notes.read",
        action: .fileRead(path: "/w/note.txt")
    ))
    let promptCounter = Counter()
    let owner = OwnerApproval(seeds: ConsentCountingSeeds(seed: seed, prompts: promptCounter))

    #expect(prepared.classification.tier == .t0)
    #expect(throws: UltronError.denied(reason: "use_read_consent_for_read_actions")) {
        try prepared.confirmExecution(using: owner, reason: "Read this note")
    }
    #expect(reads.value == 0)
    #expect(try prepared.read(using: owner) == Data("private note".utf8))
    #expect(prepared.state == .completed)
    #expect(reads.value == 1)
    #expect(promptCounter.value == 1)
}

@Test func readConsentCannotBeUsedForWritesOrUnclassifiedPaths() throws {
    let seed = try Ultron.generateSeed()
    let kernel = try makeKernel(seed)
    let prompts = Counter()
    let owner = OwnerApproval(seeds: ConsentCountingSeeds(seed: seed, prompts: prompts))

    let write = try kernel.prepare(Proposal(
        tool: "notes.write",
        action: .fileWrite(path: "/w/new.txt", mode: .createNew)
    ))
    #expect(throws: UltronError.denied(reason: "read_consent_only_allows_reads")) {
        try write.read(using: owner)
    }
    #expect(write.state == .prepared)
    #expect(prompts.value == 0)

    let unknown = try kernel.prepare(Proposal(
        tool: "notes.read",
        action: .fileRead(path: "/w/../etc/passwd")
    ))
    #expect(!unknown.classification.classified)
    #expect(throws: UltronError.denied(reason: "read_action_not_classified_as_t0")) {
        try unknown.read(using: owner)
    }
    #expect(unknown.state == .prepared)
    #expect(prompts.value == 0)
}

@Test func failedExecutionIsTerminalBecauseTheToolMayHavePartiallyRun() throws {
    struct Offline: Error {}
    let seed = try Ultron.generateSeed()
    let kernel = try makeKernel(seed)
    let calls = Counter()
    try kernel.registerTool("notes.write") { _, _ in
        calls.increment()
        throw Offline()
    }
    let prepared = try kernel.prepare(Proposal(
        tool: "notes.write",
        action: .fileWrite(path: "/w/new.txt", mode: .createNew)
    ))
    let owner = OwnerApproval(seeds: InMemorySeeds(seed: seed))

    #expect(throws: UltronError.toolFailed("Offline()")) {
        try prepared.confirmExecution(using: owner, reason: "Create this note")
    }
    #expect(prepared.state == .failed)
    #expect(calls.value == 1)
    #expect(throws: UltronError.denied(reason: "consent_not_pending")) {
        try prepared.confirmExecution(using: owner, reason: "Retry")
    }
    #expect(calls.value == 1)
}
