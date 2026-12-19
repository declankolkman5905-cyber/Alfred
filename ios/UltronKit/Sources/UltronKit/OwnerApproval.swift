import Foundation
import Security
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

/// Supplies the owner's 32-byte seed for the duration of one closure.
public protocol SeedProvider: Sendable {
    func withSeed<T>(reason: String, _ body: ([UInt8]) throws -> T) throws -> T
}

/// The owner key in the Keychain, readable only after Face ID / Touch ID
/// (or the device passcode, on Macs without biometrics). This device only;
/// never synced or backed up. Call `withSeed` off the main thread: it
/// blocks while the system shows the biometric prompt.
public struct KeychainSeedProvider: SeedProvider {
    public let service: String
    public let account: String

    public init(service: String = "com.myjarvis.app.ultron-owner", account: String = "owner-seed") {
        self.service = service
        self.account = account
    }

    /// Stores a new seed. Fails if one already exists.
    public func store(seed: [UInt8]) throws {
        guard seed.count == 32 else { throw UltronError.invalidArgument("seed must be 32 bytes") }
        var error: Unmanaged<CFError>?
        #if os(iOS)
        let flags: SecAccessControlCreateFlags = .biometryCurrentSet
        #else
        let flags: SecAccessControlCreateFlags = .userPresence
        #endif
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, flags, &error) else {
            throw UltronError.internalError("access control: \(String(describing: error?.takeRetainedValue()))")
        }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecValueData: Data(seed),
            kSecAttrAccessControl: access,
            kSecUseDataProtectionKeychain: true,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw UltronError.internalError("keychain add failed (\(status))") }
    }

    public func withSeed<T>(reason: String, _ body: ([UInt8]) throws -> T) throws -> T {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecUseDataProtectionKeychain: true,
        ]
        #if canImport(LocalAuthentication)
        let context = LAContext()
        context.localizedReason = reason
        query[kSecUseAuthenticationContext] = context
        #endif
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data, data.count == 32 else {
            throw UltronError.denied(reason: "owner_not_authenticated")
        }
        var seed = [UInt8](data)
        defer { for i in seed.indices { seed[i] = 0 } }
        return try body(seed)
    }

    /// Removes the owner key (for example, to rotate it).
    public func delete() throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecUseDataProtectionKeychain: true,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw UltronError.internalError("keychain delete failed (\(status))")
        }
    }
}

/// One action the owner is asked to approve.
public struct ApprovalItem: Sendable {
    public var tool: String
    public var action: Action
    public var ceiling: Tier

    public init(tool: String, action: Action, ceiling: Tier) {
        self.tool = tool; self.action = action; self.ceiling = ceiling
    }
}

/// Turns one owner approval (one biometric prompt) into single-use tokens,
/// each scoped to exactly one action and expiring within an hour. The
/// agent (the language model) never holds the key: it can only ask.
public struct OwnerApproval: Sendable {
    public let seeds: SeedProvider
    public let subject: String

    public init(seeds: SeedProvider, subject: String = "jarvis") {
        self.seeds = seeds
        self.subject = subject
    }

    public func approve(_ items: [ApprovalItem], reason: String, lifetime: UInt64 = 300,
                        now: UInt64 = UInt64(Date().timeIntervalSince1970)) throws -> [String] {
        let expires = now + min(max(lifetime, 1), 3_600)
        return try seeds.withSeed(reason: reason) { seed in
            try items.map { item in
                try Ultron.issueToken(seed: seed, request: IssueRequest(
                    subject: subject, tool: item.tool, action: item.action, ceiling: item.ceiling,
                    notBefore: now, expiresAt: expires))
            }
        }
    }
}
