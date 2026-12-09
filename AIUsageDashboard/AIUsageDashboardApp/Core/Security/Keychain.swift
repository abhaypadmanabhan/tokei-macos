import Foundation
import Security

public enum KeychainError: Error {
    case itemNotFound
    case duplicateItem
    case unexpectedStatus(OSStatus)
    case conversionFailed
}

/// Secrets the person pastes into Settings (the official sign-ins), kept only in Tokei's
/// own Keychain service. Providers read through this seam so tests inject an in-memory
/// fake and never touch the real Keychain.
///
/// SECURITY: implementations must never log, print or persist a secret anywhere else.
public protocol SecretStore: Sendable {
    /// The stored secret, or `nil` when none is saved.
    func secret(for account: String) async throws -> String?
    /// Whether a secret is saved, without returning it.
    func hasSecret(for account: String) async throws -> Bool
    /// Saves or replaces the secret.
    func setSecret(_ secret: String, for account: String) async throws
    /// Deletes the secret; deleting a missing one is not an error.
    func removeSecret(for account: String) async throws
}

/// One place a Keychain item can live: a service in either the data-protection keychain or
/// the file-based login keychain. The lookup query carries no accessibility filter, so an
/// item saved before the accessibility rule stays readable and removable.
struct KeychainLocation: Sendable {
    let service: String
    let dataProtection: Bool

    func query(account: String) -> [String: Any] {
        // An omitted selector can search both stores, including during legacy deletion.
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: dataProtection
        ]
    }
}

public actor Keychain {
    public static let shared = Keychain()
    public static let service = "ai.AIUsageDashboard"

    /// Where secrets are saved: the data-protection keychain, which enforces
    /// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.
    nonisolated let primary: KeychainLocation
    /// Where sign-ins saved before the move live (the login keychain, which ignores the
    /// accessibility attribute). Read as a fallback and moved to `primary` when found.
    nonisolated let legacy: KeychainLocation
    private let allowsLegacyFallback: Bool
    /// Unsigned development builds remember when they cannot reach the protected keychain.
    private(set) var primaryMissingEntitlement = false

    /// `service` is fixed in the app; it is a parameter only so tests and manual proofs can
    /// use a throwaway service instead of Tokei's real one.
    public init(service: String = Keychain.service) {
        #if DEBUG || TOKEI_AD_HOC_KEYCHAIN
        let allowsLegacyFallback = true
        #else
        let allowsLegacyFallback = false
        #endif
        self.init(
            primary: KeychainLocation(service: service, dataProtection: true),
            legacy: KeychainLocation(service: service, dataProtection: false),
            allowsLegacyFallback: allowsLegacyFallback
        )
    }

    init(primary: KeychainLocation, legacy: KeychainLocation, allowsLegacyFallback: Bool = false) {
        self.primary = primary
        self.legacy = legacy
        self.allowsLegacyFallback = allowsLegacyFallback
    }

    /// Whether saves land where the accessibility rule is enforced.
    var enforcesAccessibility: Bool { primary.dataProtection && !primaryMissingEntitlement }

    /// Saves to `primary` (add, or update when it exists) and then removes any legacy copy.
    /// Only ad-hoc development builds may save to the login keychain.
    public func save(password: String, account: String) throws {
        let data = Data(password.utf8)
        if try upsertPrimary(data, account: account) {
            try Self.remove(legacy.query(account: account))
            return
        }
        let status = Self.upsert(data, query: legacy.query(account: account))
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    }

    /// Reads `primary`, then `legacy`. A legacy hit is moved to `primary` when it can be;
    /// the legacy copy is deleted only after the move succeeds, so no sign-in is lost.
    public func retrieve(account: String) throws -> String {
        if let data = try primaryRead(account: account) { return try Self.string(data) }
        guard let data = try Self.read(legacy.query(account: account)) else {
            throw KeychainError.itemNotFound
        }
        if try upsertPrimary(data, account: account) {
            try? Self.remove(legacy.query(account: account))
        }
        return try Self.string(data)
    }

    /// Whether an item exists in either place, asking for attributes only so the secret
    /// never loads.
    public func contains(account: String) throws -> Bool {
        if !primaryMissingEntitlement {
            let status = Self.attributesStatus(primary.query(account: account))
            if status == errSecSuccess { return true }
            try notePrimaryFailure(status)
        }
        let status = Self.attributesStatus(legacy.query(account: account))
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        return true
    }

    /// Deletes from both places; deleting a missing item is not an error.
    public func delete(account: String) throws {
        if !primaryMissingEntitlement {
            let status = SecItemDelete(primary.query(account: account) as CFDictionary)
            if status != errSecSuccess { try notePrimaryFailure(status) }
        }
        try Self.remove(legacy.query(account: account))
    }

    /// What every save writes: the secret, readable only while the Mac is unlocked and never
    /// migrated to another device (credential policy, docs/10-credential-policy.md).
    static func storedAttributes(_ data: Data) -> [String: Any] {
        [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
    }

    // MARK: - Primary location

    /// `true` when saved to `primary`; `false` when `primary` lacks the entitlement.
    private func upsertPrimary(_ data: Data, account: String) throws -> Bool {
        guard !primaryMissingEntitlement else { return false }
        let status = Self.upsert(data, query: primary.query(account: account))
        if status == errSecSuccess { return true }
        if status == errSecMissingEntitlement, allowsLegacyFallback {
            primaryMissingEntitlement = true
            return false
        }
        throw KeychainError.unexpectedStatus(status)
    }

    private func primaryRead(account: String) throws -> Data? {
        guard !primaryMissingEntitlement else { return nil }
        do {
            return try Self.read(primary.query(account: account))
        } catch KeychainError.unexpectedStatus(let status) {
            try notePrimaryFailure(status)
            return nil
        }
    }

    /// Missing entitlement or not-found is recorded or ignored; anything else is an error.
    private func notePrimaryFailure(_ status: OSStatus) throws {
        if status == errSecMissingEntitlement, allowsLegacyFallback {
            primaryMissingEntitlement = true
        } else if status != errSecItemNotFound {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    // MARK: - Security framework calls

    /// Adds the item, or updates its data when one already exists. Both paths write
    /// `storedAttributes`, so an older item gains the accessibility rule on its next save.
    static func upsert(_ data: Data, query: [String: Any]) -> OSStatus {
        let stored = storedAttributes(data)
        let status = SecItemAdd(query.merging(stored) { _, new in new } as CFDictionary, nil)
        guard status == errSecDuplicateItem else { return status }
        return SecItemUpdate(query as CFDictionary, stored as CFDictionary)
    }

    /// The item's data, or `nil` when there is none.
    static func read(_ query: [String: Any]) throws -> Data? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        guard let data = result as? Data else { throw KeychainError.conversionFailed }
        return data
    }

    static func attributesStatus(_ query: [String: Any]) -> OSStatus {
        var query = query
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &result)
    }

    static func remove(_ query: [String: Any]) throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    private static func string(_ data: Data) throws -> String {
        guard let password = String(data: data, encoding: .utf8) else { throw KeychainError.conversionFailed }
        return password
    }
}

extension Keychain: SecretStore {
    public func secret(for account: String) throws -> String? {
        do {
            return try retrieve(account: account)
        } catch KeychainError.itemNotFound {
            return nil
        }
    }

    public func hasSecret(for account: String) throws -> Bool {
        try contains(account: account)
    }

    public func setSecret(_ secret: String, for account: String) throws {
        try save(password: secret, account: account)
    }

    public func removeSecret(for account: String) throws {
        try delete(account: account)
    }
}

/// The two official, opt-in sign-ins: a credential the person pastes, its Keychain account
/// name, and the live switch that must also be on before any request is made.
public enum OfficialSignIn: String, CaseIterable, Sendable {
    /// GitHub fine-grained personal access token with the user "Plan" permission (read).
    case githubBilling
    /// OpenCode Go API key.
    case opencodeGo

    public var providerID: ProviderID {
        switch self {
        case .githubBilling: return .copilot
        case .opencodeGo: return .opencode
        }
    }

    public init?(providerID: ProviderID) {
        guard let match = Self.allCases.first(where: { $0.providerID == providerID }) else { return nil }
        self = match
    }

    /// Keychain account under `Keychain.service`.
    public var keychainAccount: String {
        switch self {
        case .githubBilling: return "github.billing.token"
        case .opencodeGo: return "opencode.go.apiKey"
        }
    }

    /// UserDefaults switch, off unless the person turns it on.
    public var liveEnabledKey: String {
        switch self {
        case .githubBilling: return "copilotLiveBillingEnabled"
        case .opencodeGo: return "opencodeGoLiveQuotaEnabled"
        }
    }

    /// Prefix on every warning this sign-in produces, so Settings can show the latest one
    /// beside the field without parsing anything else.
    public var warningPrefix: String {
        switch self {
        case .githubBilling: return "GitHub billing:"
        case .opencodeGo: return "OpenCode Go:"
        }
    }
}
