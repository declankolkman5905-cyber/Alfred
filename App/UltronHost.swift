import Foundation
import Security
import UIKit
import LocalAuthentication
import UltronKit

/// Where the owner key stands, as shown in Settings → Owner key.
enum OwnerKeyStatus: Sendable {
    /// The seed and its pinned public key are in place.
    case ready
    /// The seed exists but can't be used (Face ID changed, or it doesn't match the pinned key),
    /// or only half of the pair is there. Only an explicit reset fixes it.
    case needsReset
    /// No owner key yet; Alfred creates one when ULTRON starts.
    case notSetUp
    /// The Keychain, or the app's private access group in it, can't be reached.
    case unavailable
}

/// The ULTRON kernel inside Jarvis: the owner key, the kernel, and owner-approved actions.
///
/// All state lives on one serial queue, so `start()`, approvals and resets never race and never
/// run on the main thread. The owner seed stays in the Keychain behind Face ID; only its public
/// key (not a secret) is kept beside it, so the kernel can be built at launch without a Face ID
/// prompt. Both items live in the app's private Keychain access group, never the App Group the
/// broadcast extension shares. The pinned public key changes only through `resetOwnerKey()`.
final class UltronHost: @unchecked Sendable {
    static let shared = UltronHost()

    private static let subject = "jarvis"
    private static let openTool = "jarvis.open"
    private static let keychainService = "com.myjarvis.app.ultron-owner"
    private static let seedAccount = "owner-seed"
    private static let publicKeyAccount = "owner-public-key"
    /// One approval covers one action, used at once. The token's clock starts before the Face ID
    /// prompt, so 120 s covers a slow prompt plus the open. There is no passcode fallback: the
    /// seed is readable only with the Face ID enrolled when it was created.
    private static let tokenLifetime: UInt64 = 120
    /// How long the tool waits for iOS to report whether it opened the link.
    private static let openTimeout: TimeInterval = 10
    private static let resetMessage =
        "Owner approval failed. If you changed Face ID, reset the owner key in Settings → Owner key."

    private let queue = DispatchQueue(label: "com.myjarvis.app.ultron-host", qos: .userInitiated)
    private let seeds = PinnedSeedProvider(service: keychainService, account: seedAccount)
    private let openGate = OpenGate()
    // Touched only on `queue`.
    private var kernel: UltronKernel?
    private var ownerKey: [UInt8]?
    /// Set when an approval found the seed unreadable or not matching the pinned key.
    private var keyProblem = false

    /// Starts the kernel and creates the owner key on first launch. Safe to call more than once,
    /// from any thread; never blocks the main thread.
    func start() {
        queue.async { _ = self.prepare() }
    }

    /// Opens `url` only after the owner approves with Face ID and the kernel accepts the token.
    /// `isCancelled` is checked after the approval and again on the main thread right before the
    /// open; once it returns true nothing opens. Throws a JarvisError with a short sentence Jarvis
    /// can say when refused, cancelled, stopped or unsupported.
    func openWithOwnerApproval(_ url: URL, reason: String,
                               isCancelled: @escaping @Sendable () -> Bool = { false }) async throws {
        let action = try Self.action(for: url)
        let active = await MainActor.run { UIApplication.shared.applicationState == .active }
        guard active else {
            ActionLogStore.shared.record(tool: "open_url", outcome: .failed, code: "not_active")
            throw JarvisError(message: "Open Alfred to approve this.")
        }
        try await onQueue { try self.approveAndOpen(url, action: action, reason: reason, isCancelled: isCancelled) }
    }

    /// The owner key's state, read without any prompt. Never runs on the main thread.
    var ownerKeyStatus: OwnerKeyStatus {
        get async {
            (try? await onQueue { self.currentStatus() }) ?? .unavailable
        }
    }

    /// Replaces the owner key after the device owner authenticates (Face ID or passcode). The old
    /// key stops working; anything recorded elsewhere (such as spending) is untouched.
    func resetOwnerKey() async throws {
        let context = LAContext()
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                   localizedReason: "Reset Alfred's owner key") else {
                throw JarvisError(message: "The owner key wasn't reset.")
            }
        } catch let e as JarvisError {
            throw e
        } catch let e as LAError where e.code == .passcodeNotSet {
            throw JarvisError(message: "Set a passcode on this iPhone to use an owner key.")
        } catch {
            throw JarvisError(message: "The owner key wasn't reset.")
        }
        try await onQueue { try self.replaceOwnerKey() }
    }

    /// Runs `work` on `queue` and hands back its result.
    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<T, Error>) in
            queue.async {
                do { done.resume(returning: try work()) } catch { done.resume(throwing: error) }
            }
        }
    }

    // MARK: - Link classification

    /// The kernel action a link stands for. Only https links map honestly onto a kernel resource
    /// (NETWORK: host and port). A Shortcuts link is not a PROCESS: that kind names an absolute
    /// executable path, and the kernel refuses process execution on iPhone; so it is unsupported.
    private static func action(for url: URL) throws -> Action {
        switch OwnerApprovalRules.check(url) {
        case .approvable(let host, let port): return .networkConnect(host: host, port: port)
        case .unsupported:
            ActionLogStore.shared.record(tool: "open_url", outcome: .failed, code: "link_unsupported")
            throw JarvisError(message: "This kind of link can't be approved through ULTRON yet.")
        case .invalid:
            ActionLogStore.shared.record(tool: "open_url", outcome: .failed, code: "link_invalid")
            throw JarvisError(message: "That link's address isn't valid.")
        }
    }

    // MARK: - Approval (on `queue`)

    private func approveAndOpen(_ url: URL, action: Action, reason: String,
                                isCancelled: @escaping @Sendable () -> Bool) throws {
        guard prepare(), let kernel = self.kernel, let pinned = ownerKey else {
            Self.logOpen(.failed, keyProblem ? "key_problem" : "approval_failed")
            throw JarvisError(message: keyProblem ? Self.resetMessage
                                                  : "Owner approval isn't available on this iPhone.")
        }
        let tier: Tier
        do {
            let c = try kernel.classify(action)
            guard c.classified, let t = c.tier else {
                Self.logOpen(.blockedByUltron, "ultron_unclassified")
                throw JarvisError(message: "ULTRON couldn't classify that link, so I didn't open it.")
            }
            tier = t
        } catch let e as JarvisError {
            throw e
        } catch {
            Self.logOpen(.blockedByUltron, "ultron_unclassified")
            throw JarvisError(message: "ULTRON couldn't classify that link, so I didn't open it.")
        }

        let host: String
        if case .networkConnect(let h, _) = action { host = h } else { host = "" }
        let prompt = OwnerApprovalRules.prompt(host: host, reason: reason)
        let token: String
        do {
            token = try OwnerApproval(seeds: CheckedSeeds(inner: seeds, pinned: pinned), subject: Self.subject)
                .approve([ApprovalItem(tool: Self.openTool, action: action, ceiling: tier)],
                         reason: prompt, lifetime: Self.tokenLifetime)[0]
        } catch is KeyMismatch {
            // The seed in the Keychain is not the one whose public key is pinned. Face ID only
            // unlocked it; it says nothing about who wrote it. Refuse; only a reset re-pins.
            keyProblem = true
            Self.logOpen(.failed, "key_problem")
            Self.log("ULTRON refused an approval: the owner key does not match the pinned key.")
            throw JarvisError(message: Self.resetMessage)
        } catch UltronError.denied(reason: PinnedSeedProvider.unreadable) {
            keyProblem = true
            Self.logOpen(.failed, "key_problem")
            throw JarvisError(message: Self.resetMessage)
        } catch UltronError.denied {
            Self.logOpen(.declined, "not_confirmed")
            throw JarvisError(message: "You didn't approve it, so I didn't open the link.")
        } catch {
            Self.logOpen(.failed, "approval_failed")
            throw JarvisError(message: "Owner approval failed, so I didn't open the link.")
        }
        guard !isCancelled() else {
            try? kernel.revoke(token: token)
            Self.logOpen(.failed, "stopped")
            throw JarvisError(message: "Stopped.")
        }

        let input = Data(url.absoluteString.utf8)
        let result: Data
        openGate.arm(isCancelled)
        defer { openGate.disarm() }
        do {
            result = try kernel.execute(ExecuteRequest(subject: Self.subject, tool: Self.openTool,
                                                       action: action, token: token), input: input)
        } catch UltronError.denied {
            Self.logOpen(.blockedByUltron, "ultron_refused")
            throw JarvisError(message: "ULTRON refused to open that link.")
        } catch UltronError.limitExceeded {
            Self.logOpen(.blockedByUltron, "ultron_limit")
            throw JarvisError(message: "ULTRON refused to open that link right now.")
        } catch {
            Self.logOpen(.failed, "open_failed")
            throw JarvisError(message: "I couldn't open that link.")
        }
        switch OpenResult(rawValue: String(decoding: result, as: UTF8.self)) {
        case .opened: Self.logOpen(.done, "ok"); return
        case .stopped: Self.logOpen(.failed, "stopped"); throw JarvisError(message: "Stopped.")
        case .refused: Self.logOpen(.failed, "open_failed"); throw JarvisError(message: "iOS didn't open that link.")
        case .unconfirmed, nil: Self.logOpen(.failed, "open_failed"); throw JarvisError(message: "iOS didn't confirm the link opened.")
        }
    }

    /// One action-log line for a link the pilot asked to open. Only a fixed outcome and code.
    private static func logOpen(_ outcome: ActionOutcome, _ code: String) {
        ActionLogStore.shared.record(tool: "open_url", outcome: outcome, code: code)
    }

    /// Thrown inside the seed closure, before any token is signed, when the seed's public key
    /// is not the pinned one.
    private struct KeyMismatch: Error {}

    /// Signs only with the seed whose public key is pinned.
    private struct CheckedSeeds: SeedProvider {
        let inner: PinnedSeedProvider
        let pinned: [UInt8]

        func withSeed<T>(reason: String, _ body: ([UInt8]) throws -> T) throws -> T {
            try inner.withSeed(reason: reason) { seed in
                guard try Ultron.publicKey(seed: seed) == pinned else { throw KeyMismatch() }
                return try body(seed)
            }
        }
    }

    // MARK: - Setup and reset (on `queue`)

    /// Creates the owner key if there is none and builds the kernel. Returns whether the host is ready.
    private func prepare() -> Bool {
        if kernel != nil { return true }
        do {
            let key = try ownerPublicKey()
            kernel = try Self.buildKernel(ownerKey: key, gate: openGate)
            ownerKey = key
            return true
        } catch let failure as SetupFailure {
            Self.log(failure.line)
            return false
        } catch {
            Self.log("ULTRON is off: the kernel could not start.")
            return false
        }
    }

    private struct SetupFailure: Error { let line: String }

    /// The pinned owner public key. Creates the owner key only when neither the seed nor a pinned
    /// key exists; any other mismatch waits for an explicit reset.
    private func ownerPublicKey() throws -> [UInt8] {
        guard let group = OwnerKeychain.privateGroup() else {
            throw SetupFailure(line: "ULTRON is off: the app's private Keychain group was not found.")
        }
        let (status, key) = Self.inspect(group: group, seeds: seeds)
        switch status {
        case .ready:
            guard let key else { throw SetupFailure(line: "ULTRON is off: the Keychain is unavailable.") }
            return key
        case .notSetUp:
            return try createOwnerKey(group: group)
        case .needsReset:
            keyProblem = true
            throw SetupFailure(line: "ULTRON is off: reset the owner key in Settings → Owner key.")
        case .unavailable:
            throw SetupFailure(line: "ULTRON is off: the Keychain is unavailable.")
        }
    }

    private func currentStatus() -> OwnerKeyStatus {
        guard let group = OwnerKeychain.privateGroup() else { return .unavailable }
        let (status, key) = Self.inspect(group: group, seeds: seeds)
        guard status == .ready else { return status }
        if keyProblem { return .needsReset }
        if let ownerKey, key != ownerKey { return .needsReset }
        return .ready
    }

    /// Deletes the old seed and pin, creates a new seed, pins its public key and rebuilds the kernel.
    private func replaceOwnerKey() throws {
        guard let group = OwnerKeychain.privateGroup() else {
            throw JarvisError(message: "The owner key can't be reset on this iPhone.")
        }
        kernel = nil
        ownerKey = nil
        do {
            try seeds.delete()
            guard Self.deletePin(group: group) else {
                throw SetupFailure(line: "ULTRON is off: the old owner key could not be removed.")
            }
            let key = try createOwnerKey(group: group)
            kernel = try Self.buildKernel(ownerKey: key, gate: openGate)
            ownerKey = key
            keyProblem = false
        } catch let failure as SetupFailure {
            Self.log(failure.line)
            throw JarvisError(message: "The owner key couldn't be reset.")
        } catch {
            throw JarvisError(message: "The owner key couldn't be reset.")
        }
        Self.log("ULTRON: the owner key was reset.")
    }

    /// Stores a new seed, then pins its public key. If pinning fails the new seed is removed again,
    /// so no half-made key is left behind.
    private func createOwnerKey(group: String) throws -> [UInt8] {
        var seed = try Ultron.generateSeed()
        defer { for i in seed.indices { seed[i] = 0 } }
        let key = try Ultron.publicKey(seed: seed)
        do {
            try seeds.store(seed: seed)
        } catch {
            throw SetupFailure(line: "ULTRON is off: the owner key needs a device passcode and Face ID.")
        }
        guard Self.pinPublicKey(key, group: group) else {
            try? seeds.delete()
            throw SetupFailure(line: "ULTRON is off: the Keychain is unavailable.")
        }
        return key
    }

    /// Reads both halves of the owner key without any prompt.
    private static func inspect(group: String, seeds: PinnedSeedProvider) -> (OwnerKeyStatus, [UInt8]?) {
        let seed = seeds.presence()
        let pinned = readPinnedKey(group: group)
        switch (seed, pinned) {
        case (.unavailable, _), (_, .unavailable): return (.unavailable, nil)
        case (.present, .key(let key)): return (.ready, key)
        case (.missing, .missing): return (.notSetUp, nil)
        default: return (.needsReset, nil)
        }
    }

    private static func buildKernel(ownerKey: [UInt8], gate: OpenGate) throws -> UltronKernel {
        let kernel = try UltronKernel(configuration: try configuration(ownerKey: ownerKey))
        // "jarvis.open" runs only after the kernel authorized a `network_connect` token. The input is
        // the URL, which must be https and name exactly the authorized host and port. On the main
        // thread it checks the stop hook and then opens the link, with nothing in between.
        try kernel.registerTool(openTool) { invocation, input in
            guard case .networkConnect(let host, let port) = invocation.action,
                  let url = URL(string: String(decoding: input, as: UTF8.self)),
                  (try? action(for: url)) == .networkConnect(host: host, port: port) else {
                throw UltronError.invalidArgument("link does not match the approved action")
            }
            let outcome = OpenOutcome()
            DispatchQueue.main.async {
                if gate.isStopped {
                    outcome.finish(.stopped)
                    return
                }
                UIApplication.shared.open(url, options: [:]) { accepted in
                    outcome.finish(accepted ? .opened : .refused)
                }
            }
            return Data(outcome.wait(timeout: openTimeout).rawValue.utf8)
        }
        return kernel
    }

    private static func configuration(ownerKey: [UInt8]) throws -> KernelConfiguration {
        let fm = FileManager.default
        var roots: [String] = []
        do {
            let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                     appropriateFor: nil, create: true)
            guard let path = canonicalFilePath(support) else { throw CocoaError(.fileNoSuchFile) }
            roots.append(path)
        } catch {
            throw SetupFailure(line: "ULTRON is off: the app's storage folder is unavailable.")
        }
        if let group = SharedScreen.container, let path = canonicalFilePath(group) {
            roots.append(path)
        }
        var config = KernelConfiguration(workspaceRoots: roots, trustedOwnerKeys: [ownerKey.hex],
                                         forbiddenPrefixes: [], builtinFileTools: false)
        config.allowProcessExecution = false   // iPhone apps cannot spawn processes
        config.pdpTimeoutMs = 1_000            // in-process decisions take microseconds; fail closed after 1 s
        config.maxTokenLifetimeSecs = 300      // owner tokens are minted for immediate use
        config.maxReadBytes = 1 << 20          // no file tools are registered; keep any read small
        return config
    }

    // MARK: - Opening

    private enum OpenResult: String { case opened, refused, stopped, unconfirmed }

    /// The stop hook of the one open in flight. With none armed it reports stopped, so a late
    /// main-thread block (after the tool gave up waiting) opens nothing.
    private final class OpenGate: @unchecked Sendable {
        private let lock = NSLock()
        private var check: (@Sendable () -> Bool)?

        func arm(_ isCancelled: @escaping @Sendable () -> Bool) {
            lock.lock(); check = isCancelled; lock.unlock()
        }

        func disarm() {
            lock.lock(); check = nil; lock.unlock()
        }

        var isStopped: Bool {
            lock.lock(); let c = check; lock.unlock()
            return c?() ?? true
        }
    }

    /// iOS's answer to one open request, waited for by the tool on the kernel's thread.
    private final class OpenOutcome: @unchecked Sendable {
        private let done = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var result = OpenResult.unconfirmed

        func finish(_ value: OpenResult) {
            lock.lock(); result = value; lock.unlock()
            done.signal()
        }

        func wait(timeout: TimeInterval) -> OpenResult {
            guard done.wait(timeout: .now() + timeout) == .success else { return .unconfirmed }
            lock.lock(); defer { lock.unlock() }
            return result
        }
    }

    // MARK: - Keychain

    /// One owner-key item: this service, this account, the app's private group only.
    private static func item(_ account: String, group: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: keychainService,
            kSecAttrAccount: account,
            kSecAttrAccessGroup: group,
            kSecUseDataProtectionKeychain: true,
        ]
    }

    private enum PinnedKey { case key([UInt8]), missing, damaged, unavailable }

    private static func readPinnedKey(group: String) -> PinnedKey {
        var query = item(publicKeyAccount, group: group)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var found: CFTypeRef?
        switch OwnerKeychain.copy(query, group: group, &found) {
        case errSecSuccess:
            guard let data = found as? Data, data.count == 32 else { return .damaged }
            return .key([UInt8](data))
        case errSecItemNotFound: return .missing
        default: return .unavailable
        }
    }

    /// Pins `key` as the owner public key. Called only while creating an owner key (first setup,
    /// or `resetOwnerKey`, which removed the old pin first); a pin left over from a failed attempt
    /// is updated in place. Not a secret; this device only, readable after first unlock.
    private static func pinPublicKey(_ key: [UInt8], group: String) -> Bool {
        var add = item(publicKeyAccount, group: group)
        add[kSecValueData] = Data(key)
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = OwnerKeychain.add(add, group: group)
        guard status == errSecDuplicateItem else { return status == errSecSuccess }
        let update: [CFString: Any] = [kSecValueData: Data(key)]
        return OwnerKeychain.update(item(publicKeyAccount, group: group), group: group, update) == errSecSuccess
    }

    /// Removes the pinned public key (for a reset). Succeeds if there is none.
    private static func deletePin(group: String) -> Bool {
        let status = OwnerKeychain.delete(item(publicKeyAccount, group: group), group: group)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    // MARK: - Log

    /// One fixed line, never a key, token, URL or reason.
    private static func log(_ line: String) {
        Task { @MainActor in Assistant.shared.addLog("system", line) }
    }
}

/// The owner seed in the Keychain, pinned to the app's private access group, readable only with
/// the Face ID enrolled when it was stored (no passcode fallback). This device only; never synced
/// or backed up. Call `withSeed` off the main thread: it blocks while Face ID is shown.
struct PinnedSeedProvider: SeedProvider {
    /// The `UltronError.denied` reason when the seed can't be read at all (gone, or invalidated by
    /// a Face ID change), as opposed to the owner not approving.
    static let unreadable = "owner_key_unreadable"

    let service: String
    let account: String

    enum Presence { case present, missing, unavailable }

    private func query(group: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrAccessGroup: group,
            kSecUseDataProtectionKeychain: true,
        ]
    }

    /// Stores a new seed. Fails if one already exists.
    func store(seed: [UInt8]) throws {
        guard seed.count == 32 else { throw UltronError.invalidArgument("seed must be 32 bytes") }
        guard let group = OwnerKeychain.privateGroup() else {
            throw UltronError.internalError("private keychain group unavailable")
        }
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil) else {
            throw UltronError.internalError("access control unavailable")
        }
        var add = query(group: group)
        add[kSecValueData] = Data(seed)
        add[kSecAttrAccessControl] = access
        let status = OwnerKeychain.add(add, group: group)
        guard status == errSecSuccess else { throw UltronError.internalError("keychain add failed (\(status))") }
    }

    func withSeed<T>(reason: String, _ body: ([UInt8]) throws -> T) throws -> T {
        guard let group = OwnerKeychain.privateGroup() else {
            throw UltronError.denied(reason: Self.unreadable)
        }
        var read = query(group: group)
        read[kSecReturnData] = true
        read[kSecMatchLimit] = kSecMatchLimitOne
        let context = LAContext()
        context.localizedReason = reason
        read[kSecUseAuthenticationContext] = context
        var item: CFTypeRef?
        let status = OwnerKeychain.copy(read, group: group, &item)
        if status == errSecItemNotFound { throw UltronError.denied(reason: Self.unreadable) }
        guard status == errSecSuccess, let data = item as? Data, data.count == 32 else {
            throw UltronError.denied(reason: "owner_not_authenticated")
        }
        var seed = [UInt8](data)
        defer { for i in seed.indices { seed[i] = 0 } }
        return try body(seed)
    }

    /// Whether the seed exists, without reading it and without any prompt.
    func presence() -> Presence {
        guard let group = OwnerKeychain.privateGroup() else { return .unavailable }
        let context = LAContext()
        context.interactionNotAllowed = true
        var find = query(group: group)
        find[kSecReturnAttributes] = true
        find[kSecMatchLimit] = kSecMatchLimitOne
        find[kSecUseAuthenticationContext] = context
        var found: CFTypeRef?
        switch OwnerKeychain.copy(find, group: group, &found) {
        case errSecSuccess, errSecInteractionNotAllowed: return .present
        case errSecItemNotFound: return .missing
        default: return .unavailable
        }
    }

    /// Removes the seed (for a reset). Succeeds if there is none.
    func delete() throws {
        guard let group = OwnerKeychain.privateGroup() else {
            throw UltronError.internalError("private keychain group unavailable")
        }
        let status = OwnerKeychain.delete(query(group: group), group: group)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw UltronError.internalError("keychain delete failed (\(status))")
        }
    }
}

/// Every owner-key Keychain call goes through here. Each call sets kSecAttrAccessGroup to the
/// app's own group itself, so no query can search, or write to, every group the app can reach
/// (the App Group the broadcast extension shares is one of them).
private enum OwnerKeychain {
    private static let lock = NSLock()
    private static var cachedGroup: String?

    /// The app's own application-identifier group (team ID + bundle ID), learned once by adding a
    /// throwaway item with no group and reading back where iOS put it. Anything else, such as an
    /// App Group, is refused.
    static func privateGroup() -> String? {
        lock.lock(); defer { lock.unlock() }
        if let cachedGroup { return cachedGroup }
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil }
        // The probe is the one Keychain call without kSecAttrAccessGroup: it is how the group is found.
        let service = "com.myjarvis.app.ultron-group-probe", account = UUID().uuidString
        let probe: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecValueData: Data(),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecReturnAttributes: true,
            kSecUseDataProtectionKeychain: true,
        ]
        var added: CFTypeRef?
        guard SecItemAdd(probe as CFDictionary, &added) == errSecSuccess,
              let attributes = added as? [CFString: Any],
              let group = attributes[kSecAttrAccessGroup] as? String else {
            return nil
        }
        let cleanup: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecUseDataProtectionKeychain: true,
        ]
        _ = delete(cleanup, group: group)
        guard OwnerApprovalRules.isAppIdentifierGroup(group, bundleID: bundleID) else { return nil }
        cachedGroup = group
        return group
    }

    static func add(_ query: [CFString: Any], group: String) -> OSStatus {
        var q = query; q[kSecAttrAccessGroup] = group
        return SecItemAdd(q as CFDictionary, nil)
    }

    static func copy(_ query: [CFString: Any], group: String, _ result: inout CFTypeRef?) -> OSStatus {
        var q = query; q[kSecAttrAccessGroup] = group
        return SecItemCopyMatching(q as CFDictionary, &result)
    }

    static func update(_ query: [CFString: Any], group: String, _ changes: [CFString: Any]) -> OSStatus {
        var q = query; q[kSecAttrAccessGroup] = group
        return SecItemUpdate(q as CFDictionary, changes as CFDictionary)
    }

    static func delete(_ query: [CFString: Any], group: String) -> OSStatus {
        var q = query; q[kSecAttrAccessGroup] = group
        return SecItemDelete(q as CFDictionary)
    }
}
