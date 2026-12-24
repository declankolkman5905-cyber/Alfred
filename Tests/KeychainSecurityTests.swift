import XCTest
import Security
@testable import Jarvis

/// Provider and cloud-voice credentials must remain on the device that received them.
final class KeychainSecurityTests: XCTestCase {
    private func accessibility(of account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "jarvis",
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let attributes = result as? [String: Any] else { return nil }
        return attributes[kSecAttrAccessible as String] as? String
    }

    func testNewCredentialItemsAreDeviceOnly() {
        let account = "key.security-test-\(UUID().uuidString)"
        defer { _ = Keychain.set(account, "") }

        XCTAssertTrue(Keychain.set(account, "synthetic-test-value"))
        XCTAssertEqual(
            accessibility(of: account),
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
    }

    func testReadingLegacyCredentialUpgradesItWithoutLosingTheValue() {
        let account = "key.security-test-\(UUID().uuidString)"
        defer { _ = Keychain.set(account, "") }

        XCTAssertTrue(Keychain.set(account, "synthetic-test-value", accessible: kSecAttrAccessibleAfterFirstUnlock))
        XCTAssertEqual(accessibility(of: account), kSecAttrAccessibleAfterFirstUnlock as String)

        XCTAssertEqual(Keychain.get(account), "synthetic-test-value")
        XCTAssertEqual(
            accessibility(of: account),
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
    }
}
