import Security
import XCTest
@testable import AIUsageDashboardCore

/// Credential policy (docs/10-credential-policy.md) on Tokei's own Keychain wrapper. Checks the
/// query dictionaries only: no real Keychain item is touched here.
final class KeychainPolicyTests: XCTestCase {
    func testSaveWritesSecretAsWhenUnlockedThisDeviceOnly() {
        let stored = Keychain.storedAttributes(Data("fake".utf8))

        XCTAssertEqual(stored[kSecValueData as String] as? Data, Data("fake".utf8))
        XCTAssertEqual(
            stored[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
            "never readable while locked, never restored to another Mac"
        )
        XCTAssertNil(stored[kSecAttrSynchronizable as String], "never synced through iCloud Keychain")
    }

    func testLookupDoesNotFilterOnAccessibilitySoOlderItemsStayReachable() {
        let query = Keychain(service: "test.service").baseQuery(account: "acct")

        XCTAssertEqual(query[kSecAttrService as String] as? String, "test.service")
        XCTAssertEqual(query[kSecAttrAccount as String] as? String, "acct")
        XCTAssertNil(query[kSecAttrAccessible as String])
        XCTAssertNil(query[kSecValueData as String], "a lookup never carries the secret")
    }
}
