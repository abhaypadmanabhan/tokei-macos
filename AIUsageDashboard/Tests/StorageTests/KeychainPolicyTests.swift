import Security
import XCTest
@testable import AIUsageDashboardCore

/// Credential policy (docs/10-credential-policy.md) on Tokei's own Keychain wrapper, run
/// against the real Keychain in a throwaway service that `tearDown` deletes. Tokei's own
/// service is never touched.
final class KeychainPolicyTests: XCTestCase {
    private var service = ""

    override func setUpWithError() throws {
        try super.setUpWithError()
        service = "ai.AIUsageDashboard.tests.\(UUID().uuidString)"
        // Probe the login keychain used by the migration fixtures, without prompting.
        let probe = KeychainLocation(service: service, dataProtection: false).query(account: "probe")
        defer { SecItemDelete(probe as CFDictionary) }
        var add = probe
        add[kSecValueData as String] = Data("probe".utf8)
        add[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        if SecItemAdd(add as CFDictionary, nil) == errSecInteractionNotAllowed {
            throw XCTSkip("needs a GUI login session: Keychain returns -25308 (#180)")
        }
    }

    override func tearDown() {
        for location in locations(service) + simulatedLocations() {
            SecItemDelete(location.query(account: "acct") as CFDictionary)
        }
        super.tearDown()
    }

    // MARK: - Save

    func testSaveAddsThenReplacesTheSecretWithOneItem() async throws {
        let keychain = Keychain(service: service)

        try await keychain.save(password: "one", account: "acct")
        let afterAdd = try await keychain.retrieve(account: "acct")
        try await keychain.save(password: "two", account: "acct")
        let afterReplace = try await keychain.retrieve(account: "acct")

        XCTAssertEqual(afterAdd, "one")
        XCTAssertEqual(afterReplace, "two", "a second save replaces, it does not fail as a duplicate")
        XCTAssertEqual(itemCount(locations(service)), 1)
    }

    func testStoredItemIsWhenUnlockedThisDeviceOnly() async throws {
        let keychain = Keychain(service: service)
        try await keychain.save(password: "fake", account: "acct")

        guard await keychain.enforcesAccessibility else {
            let missingEntitlement = await keychain.primaryMissingEntitlement
            XCTAssertTrue(missingEntitlement, "the login keychain is used only when the entitlement is missing")
            throw XCTSkip("this test host has no keychain entitlement (-34018); see policy known limits")
        }
        let attributes = try XCTUnwrap(storedAttributes(Keychain(service: service).primary))
        XCTAssertEqual(
            attributes[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
        )
    }

    func testProtectedBuildRefusesLoginKeychainFallback() async throws {
        let primary = locations(service)[0]
        let legacy = locations(service)[1]
        guard SecItemDelete(primary.query(account: "acct") as CFDictionary) == errSecMissingEntitlement else {
            throw XCTSkip("requires an ad-hoc test host without a Keychain entitlement")
        }
        seed("old-token", in: legacy)
        let keychain = Keychain(primary: primary, legacy: legacy, allowsLegacyFallback: false)

        do {
            try await keychain.save(password: "new", account: "acct")
            XCTFail("a signed build must fail when the protected store is unavailable")
        } catch KeychainError.unexpectedStatus(let status) {
            XCTAssertEqual(status, errSecMissingEntitlement)
        }
        do {
            _ = try await keychain.retrieve(account: "acct")
            XCTFail("a signed build must not return an unprotected legacy credential")
        } catch KeychainError.unexpectedStatus(let status) {
            XCTAssertEqual(status, errSecMissingEntitlement)
        }
        XCTAssertEqual(try Keychain.read(legacy.query(account: "acct")), Data("old-token".utf8))
    }

    func testSaveWritesWhenUnlockedThisDeviceOnlyAndNeverSyncs() {
        let stored = Keychain.storedAttributes(Data("fake".utf8))

        XCTAssertEqual(stored[kSecValueData as String] as? Data, Data("fake".utf8))
        XCTAssertEqual(
            stored[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
            "never readable while locked, never restored to another Mac"
        )
        XCTAssertNil(stored[kSecAttrSynchronizable as String], "never synced through iCloud Keychain")
    }

    // MARK: - Migration of sign-ins saved before the move

    func testLegacySignInMovesToPrimaryAndStaysReadable() async throws {
        let (primary, legacy) = (simulatedLocations()[0], simulatedLocations()[1])
        seed("old-token", in: legacy)
        let keychain = Keychain(primary: primary, legacy: legacy)

        let secret = try await keychain.retrieve(account: "acct")

        XCTAssertEqual(secret, "old-token")
        XCTAssertEqual(try Keychain.read(primary.query(account: "acct")), Data("old-token".utf8))
        XCTAssertNil(try Keychain.read(legacy.query(account: "acct")), "legacy copy removed after the move")
    }

    func testSaveAfterMoveLeavesNoLegacyCopy() async throws {
        let (primary, legacy) = (simulatedLocations()[0], simulatedLocations()[1])
        seed("old-token", in: legacy)
        let keychain = Keychain(primary: primary, legacy: legacy)

        try await keychain.save(password: "new", account: "acct")

        XCTAssertEqual(try Keychain.read(primary.query(account: "acct")), Data("new".utf8))
        XCTAssertNil(try Keychain.read(legacy.query(account: "acct")))
    }

    func testLegacySignInSurvivesWhenPrimaryIsUnavailable() async throws {
        let legacy = locations(service)[1]
        seed("old-token", in: legacy)
        let keychain = Keychain(service: service)

        let secret = try await keychain.retrieve(account: "acct")
        let found = try await keychain.contains(account: "acct")

        XCTAssertEqual(secret, "old-token")
        XCTAssertTrue(found)
        XCTAssertEqual(itemCount(locations(service)), 1, "moved or kept, never lost or doubled")
    }

    func testDeleteRemovesBothCopies() async throws {
        let (primary, legacy) = (simulatedLocations()[0], simulatedLocations()[1])
        seed("a", in: primary)
        seed("b", in: legacy)
        let keychain = Keychain(primary: primary, legacy: legacy)

        try await keychain.delete(account: "acct")
        let found = try await keychain.contains(account: "acct")

        XCTAssertFalse(found)
        XCTAssertEqual(itemCount([primary, legacy]), 0)
    }

    // MARK: - Lookup keys

    func testLookupDoesNotFilterOnAccessibilitySoOlderItemsStayReachable() {
        let primary = Keychain(service: "test.service").primary.query(account: "acct")
        let legacy = Keychain(service: "test.service").legacy.query(account: "acct")

        XCTAssertEqual(primary[kSecAttrService as String] as? String, "test.service")
        XCTAssertEqual(primary[kSecUseDataProtectionKeychain as String] as? Bool, true)
        XCTAssertEqual(legacy[kSecUseDataProtectionKeychain as String] as? Bool, false,
                       "legacy lookup and cleanup must never touch the protected copy")
        for query in [primary, legacy] {
            XCTAssertNil(query[kSecAttrAccessible as String])
            XCTAssertNil(query[kSecValueData as String], "a lookup never carries the secret")
        }
    }

    // MARK: - Helpers

    /// The real pair for `service`: data-protection primary, login-keychain legacy.
    private func locations(_ service: String) -> [KeychainLocation] {
        [
            KeychainLocation(service: service, dataProtection: true),
            KeychainLocation(service: service, dataProtection: false)
        ]
    }

    /// Two login-keychain services standing in for primary and legacy, so the move runs on
    /// real items even where the data-protection keychain needs an entitlement.
    private func simulatedLocations() -> [KeychainLocation] {
        [
            KeychainLocation(service: service + ".primary", dataProtection: false),
            KeychainLocation(service: service, dataProtection: false)
        ]
    }

    private func seed(_ secret: String, in location: KeychainLocation) {
        var add = location.query(account: "acct")
        add[kSecValueData as String] = Data(secret.utf8)
        XCTAssertEqual(SecItemAdd(add as CFDictionary, nil), errSecSuccess)
    }

    private func itemCount(_ locations: [KeychainLocation]) -> Int {
        locations.reduce(0) { total, location in
            var query = location.query(account: "acct")
            query[kSecReturnAttributes as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitAll
            var result: AnyObject?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return total }
            return total + ((result as? [Any])?.count ?? 0)
        }
    }

    private func storedAttributes(_ location: KeychainLocation) -> [String: Any]? {
        var query = location.query(account: "acct")
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? [String: Any]
    }
}
