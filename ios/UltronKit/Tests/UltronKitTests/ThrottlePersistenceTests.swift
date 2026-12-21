import Foundation
import Testing
@testable import UltronKit

private func makeSpendStatePath() throws -> (directory: URL, path: String) {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ultron-spend-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
    )
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o700],
        ofItemAtPath: directory.path
    )
    let canonical = try #require(canonicalFilePath(directory))
    return (directory, canonical + "/spend-state.bin")
}

private func persistentThrottleLimits(_ path: String) -> ThrottleLimits {
    ThrottleLimits(
        maxContextTokens: 100_000,
        maxAgentSlots: 2,
        maxSpendMicros: 1_000_000,
        spendWindowSecs: 3_600,
        spendStatePath: path
    )
}

@Test func durableThrottleSpendSurvivesKernelRecreation() throws {
    let state = try makeSpendStatePath()
    defer { try? FileManager.default.removeItem(at: state.directory) }

    do {
        let throttle = try UltronThrottle(limits: persistentThrottleLimits(state.path))
        let lease = try throttle.registerAgent("jarvis")
        let reservation = try throttle.reserve(
            lease: lease,
            requestKey: 1,
            amounts: ResourceAmounts(spendMicros: 250_000)
        )
        try throttle.settle(lease: lease, reservation: reservation, actualSpendMicros: 200_000)
        #expect(try throttle.usage().windowSpendMicros == 200_000)
    }

    let reopened = try UltronThrottle(limits: persistentThrottleLimits(state.path))
    #expect(try reopened.usage().windowSpendMicros == 200_000)
    let lease = try reopened.registerAgent("jarvis")
    #expect(throws: UltronError.limitExceeded(reason: "spend_exhausted")) {
        try reopened.reserve(
            lease: lease,
            requestKey: 2,
            amounts: ResourceAmounts(spendMicros: 900_000)
        )
    }
}

@Test func interruptedThrottleRequestIsChargedAndNeedsOwnerReview() throws {
    let state = try makeSpendStatePath()
    defer { try? FileManager.default.removeItem(at: state.directory) }

    do {
        let throttle = try UltronThrottle(limits: persistentThrottleLimits(state.path))
        let lease = try throttle.registerAgent("jarvis")
        _ = try throttle.reserve(
            lease: lease,
            requestKey: 1,
            amounts: ResourceAmounts(spendMicros: 400_000)
        )
        // Dropping the instance simulates process death before settle/release.
    }

    let reopened = try UltronThrottle(limits: persistentThrottleLimits(state.path))
    #expect(try reopened.usage().windowSpendMicros == 400_000)
    #expect(try reopened.usage().circuitOpen)
    let lease = try reopened.registerAgent("jarvis")
    #expect(throws: UltronError.limitExceeded(reason: "circuit_open")) {
        try reopened.reserve(
            lease: lease,
            requestKey: 2,
            amounts: ResourceAmounts(spendMicros: 1)
        )
    }

    try reopened.resetCircuit(owner: InMemorySeeds(seed: try Ultron.generateSeed()))
    #expect(!(try reopened.usage().circuitOpen))
    let afterReview = try reopened.reserve(
        lease: lease,
        requestKey: 3,
        amounts: ResourceAmounts(spendMicros: 100_000)
    )
    try reopened.release(lease: lease, reservation: afterReview)
}

@Test func persistentThrottleAllowsOnlyOneLiveOwnerOfAStateFile() throws {
    let state = try makeSpendStatePath()
    defer { try? FileManager.default.removeItem(at: state.directory) }

    let first = try UltronThrottle(limits: persistentThrottleLimits(state.path))
    #expect(throws: UltronError.configuration("persistent spend state could not be opened or validated")) {
        _ = try UltronThrottle(limits: persistentThrottleLimits(state.path))
    }
    withExtendedLifetime(first) {}
}
