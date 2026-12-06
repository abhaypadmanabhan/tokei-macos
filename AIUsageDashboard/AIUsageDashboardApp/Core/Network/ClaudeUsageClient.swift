import Foundation
import os

public protocol ClaudeUsageClient: Sendable {
    func fetchQuotaWindows() async throws -> [QuotaWindow]
    /// The windows plus why they came from the cache, when they did (issue #96): a reading
    /// served during a pause or after a failed request is not a current, eligible one.
    func fetchQuotaReading() async throws -> ClaudeQuotaReading
}

extension ClaudeUsageClient {
    public func fetchQuotaReading() async throws -> ClaudeQuotaReading {
        ClaudeQuotaReading(windows: try await fetchQuotaWindows(), fallback: nil)
    }
}

public struct ClaudeQuotaReading: Sendable {
    /// Why cached windows stand in for a live answer.
    public enum Fallback: Equatable, Sendable {
        /// Claude asked Tokei to wait; it asks again at `until` when known.
        case cooldown(until: Date?)
        /// The request failed (offline, server error).
        case requestFailed
    }

    public let windows: [QuotaWindow]
    public let fallback: Fallback?

    public init(windows: [QuotaWindow], fallback: Fallback?) {
        self.windows = windows
        self.fallback = fallback
    }
}

public protocol ClaudeUsageCredentialsReading: Sendable {
    func readCredentials() async throws -> ClaudeUsageCredentials
}

public struct ClaudeUsageCredentials: Equatable, Sendable {
    public let accessToken: String
    public let expiresAt: Date?

    public init(accessToken: String, expiresAt: Date? = nil) {
        self.accessToken = accessToken
        self.expiresAt = expiresAt
    }

    func isExpired(at date: Date) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= date
    }
}

public enum ClaudeUsageError: LocalizedError, Sendable {
    case missingCredentials
    case expiredCredentials
    case unauthorized
    /// `until` is the persisted cooldown's end, when it could be read.
    case cooldownActive(until: Date?)
    case unexpectedResponse
    case unrecognizedResponse
    case httpStatus(Int)
    case rateLimited(retryAfter: TimeInterval?)

    public var errorDescription: String? {
        switch self {
        case .missingCredentials:
            "Claude usage credentials could not be found. Run `claude` once, then try again."
        case .expiredCredentials:
            "Claude usage credentials are expired. Run `claude` once, then try again."
        case .unauthorized:
            "Claude usage credentials were rejected. Run `claude` once, then try again."
        case .cooldownActive:
            "Claude usage is cooling down after a rate limit."
        case .unexpectedResponse:
            "Claude usage returned an unexpected response."
        case .unrecognizedResponse:
            "Claude usage response shape was unrecognized."
        case .httpStatus(let statusCode):
            "Claude usage returned HTTP \(statusCode)."
        case .rateLimited:
            "Claude usage is rate limited."
        }
    }
}

/// Reads a generic-password value via the `security` CLI, avoiding the GUI authorization
/// prompt that `SecItemCopyMatching` raises for keychain items owned by another process.
/// Injected so tests can simulate exit 0 + payload, non-zero exit, and timeout without
/// touching the real Keychain.
public protocol KeychainPasswordSpawning: Sendable {
    func readPassword(service: String) -> String?
}

/// Default reader: spawns `/usr/bin/security find-generic-password -s <service> -w`.
///
/// Why this replaces `SecItemCopyMatching`: the `"Claude Code-credentials"` item is owned and
/// recreated by the Claude Code CLI on every OAuth refresh. Its ACL trusts `/usr/bin/security`
/// (the context the CLI created it in), and that trust survives the CLI deleting+recreating the
/// item each rotation — unlike an in-process grant to Tokei, which macOS re-prompts for and which
/// the CLI wipes on every recreate. Spawning `security` therefore reads with no dialog.
public struct SecurityCLIKeychainReader: KeychainPasswordSpawning {
    private let timeout: TimeInterval

    public init(timeout: TimeInterval = 2) {
        self.timeout = timeout
    }

    public func readPassword(service: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", service, "-w"]

        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let semaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in semaphore.signal() }

        do {
            try process.run()
        } catch {
            return nil
        }

        // Hard timeout so a hung `security` never blocks the sync loop. The token payload is well
        // under the pipe buffer, so reading after exit cannot deadlock.
        if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }

        guard process.terminationStatus == 0 else { return nil }

        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        let output = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return output.isEmpty ? nil : output
    }
}

public struct DefaultClaudeUsageCredentialsReader: ClaudeUsageCredentialsReading {
    private let credentialsURL: URL
    private let keychainReader: KeychainPasswordSpawning
    private let keychainService: String

    /// Reads the credentials belonging to one specific account. Each `CLAUDE_CONFIG_DIR`
    /// has its own Keychain item and its own `.credentials.json` — see `ClaudeAccount`.
    public init(
        account: ClaudeAccount,
        keychainReader: KeychainPasswordSpawning = SecurityCLIKeychainReader()
    ) {
        self.credentialsURL = account.configDirectory
            .appendingPathComponent(".credentials.json", isDirectory: false)
        self.keychainService = account.keychainService
        self.keychainReader = keychainReader
    }

    public init(
        credentialsURL: URL? = nil,
        keychainReader: KeychainPasswordSpawning = SecurityCLIKeychainReader()
    ) {
        self.credentialsURL = credentialsURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/.credentials.json")
        self.keychainService = ClaudeAccount.baseKeychainService
        self.keychainReader = keychainReader
    }

    public func readCredentials() async throws -> ClaudeUsageCredentials {
        // 1. File first — cheap, cross-platform. On macOS this file is absent (Claude Code stores
        //    credentials only in Keychain) so this is a no-op here, but it is the correct primary
        //    path on Linux/Windows and future-proofs the reader. Only accept it when it is NOT
        //    already expired: a stale leftover file would otherwise shadow a fresh Keychain token
        //    and wedge the reader in a permanent `.expiredCredentials` state. An expired file cred
        //    falls through to the Keychain read below.
        if let data = try? Data(contentsOf: credentialsURL),
           let credentials = try? Self.decodeCredentials(data),
           !credentials.isExpired(at: Date()) {
            return credentials
        }

        // 2. macOS load-bearing read — spawn `security -w` (see SecurityCLIKeychainReader) instead
        //    of SecItemCopyMatching. No GUI prompt, survives the CLI recreating the item. The spawn
        //    blocks (up to its timeout) on a semaphore, so run it OFF the Swift-concurrency
        //    cooperative pool — otherwise a hung `security` parks a cooperative thread and can
        //    starve unrelated async work under concurrent syncs.
        let reader = keychainReader
        let service = keychainService
        let raw = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: reader.readPassword(service: service))
            }
        }
        if let raw, let credentials = try? Self.decodeCredentials(Data(raw.utf8)) {
            return credentials
        }

        // 3. Calm disconnected state — no dialog storm, no retry. A single failed read is final for
        //    this cycle; the caller surfaces "Claude not connected" until the user acts / relaunches.
        throw ClaudeUsageError.missingCredentials
    }

    static func decodeCredentials(_ data: Data) throws -> ClaudeUsageCredentials {
        if let object = try? JSONSerialization.jsonObject(with: data),
           let token = findString(in: object, keys: ["accessToken", "access_token"]) {
            return ClaudeUsageCredentials(
                accessToken: token,
                expiresAt: findExpiry(in: object)
            )
        }

        let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw ClaudeUsageError.missingCredentials }
        return ClaudeUsageCredentials(accessToken: token)
    }

    private static func findString(in value: Any, keys: Set<String>) -> String? {
        if let dictionary = value as? [String: Any] {
            for (key, candidate) in dictionary {
                if keys.contains(key), let string = candidate as? String, !string.isEmpty {
                    return string
                }
            }
            for candidate in dictionary.values {
                if let found = findString(in: candidate, keys: keys) { return found }
            }
        } else if let array = value as? [Any] {
            for candidate in array {
                if let found = findString(in: candidate, keys: keys) { return found }
            }
        }
        return nil
    }

    private static func findExpiry(in value: Any) -> Date? {
        findDate(in: value, keys: ["expiresAt", "expires_at", "expiration", "expirationTime"])
    }

    private static func findDate(in value: Any, keys: Set<String>) -> Date? {
        if let dictionary = value as? [String: Any] {
            for (key, candidate) in dictionary where keys.contains(key) {
                if let date = date(from: candidate) { return date }
            }
            for candidate in dictionary.values {
                if let found = findDate(in: candidate, keys: keys) { return found }
            }
        } else if let array = value as? [Any] {
            for candidate in array {
                if let found = findDate(in: candidate, keys: keys) { return found }
            }
        }
        return nil
    }

    private static func date(from value: Any) -> Date? {
        if let string = value as? String {
            return JSONLDateParsing.iso8601(string) ?? Double(string).map(timestampDate)
        }
        if let double = value as? Double { return timestampDate(double) }
        if let int = value as? Int { return timestampDate(Double(int)) }
        if let number = value as? NSNumber { return timestampDate(number.doubleValue) }
        return nil
    }

    private static func timestampDate(_ value: Double) -> Date {
        let seconds = value > 10_000_000_000 ? value / 1000 : value
        return Date(timeIntervalSince1970: seconds)
    }
}

public actor ClaudeUsageClientImpl: ClaudeUsageClient {
    private let urlSession: URLSession
    private let credentialsReader: ClaudeUsageCredentialsReading
    private let cacheURL: URL
    private let cooldownStore: CooldownStore
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async -> Void

    /// A client bound to one Claude account. Cache and cooldown files are keyed by account
    /// so two accounts can't overwrite each other's readings (which would make whichever
    /// synced last stand in for both).
    public init(
        account: ClaudeAccount,
        urlSession: URLSession? = nil,
        keychainReader: KeychainPasswordSpawning = SecurityCLIKeychainReader(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            urlSession: urlSession,
            credentialsReader: DefaultClaudeUsageCredentialsReader(
                account: account,
                keychainReader: keychainReader
            ),
            cacheURL: Self.defaultStorageURL(filename: "claude-usage-cache\(account.storageKey).json"),
            cooldownURL: Self.defaultStorageURL(filename: "claude-usage-cooldown\(account.storageKey).json"),
            now: now
        )
    }

    public init(
        urlSession: URLSession? = nil,
        credentialsReader: ClaudeUsageCredentialsReading = DefaultClaudeUsageCredentialsReader(),
        cacheURL: URL? = nil,
        cooldownURL: URL? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { interval in
            guard interval > 0 else { return }
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
    ) {
        self.urlSession = urlSession ?? UsageHTTPSession.shared
        self.credentialsReader = credentialsReader
        self.cacheURL = cacheURL ?? Self.defaultStorageURL(filename: "claude-usage-cache.json")
        self.cooldownStore = CooldownStore(
            cooldownURL: cooldownURL ?? Self.defaultStorageURL(filename: "claude-usage-cooldown.json"),
            now: now
        )
        self.now = now
        self.sleep = sleep
    }

    public func fetchQuotaWindows() async throws -> [QuotaWindow] {
        try await fetchQuotaReading().windows
    }

    public func fetchQuotaReading() async throws -> ClaudeQuotaReading {
        let referenceDate = now()
        if let fresh = cachedWindows(at: referenceDate, maxAge: Self.freshReadingInterval, stale: false) {
            return ClaudeQuotaReading(windows: fresh, fallback: nil)
        }

        if cooldownStore.isActive(at: referenceDate) {
            let until = cooldownStore.read()?.until
            if let stale = cachedWindows(at: referenceDate, maxAge: Self.maxStaleInterval, stale: true) {
                return ClaudeQuotaReading(windows: stale, fallback: .cooldown(until: until))
            }
            throw ClaudeUsageError.cooldownActive(until: until)
        }

        let credentials = try await credentialsReader.readCredentials()
        guard !credentials.isExpired(at: referenceDate) else {
            throw ClaudeUsageError.expiredCredentials
        }

        do {
            let windows = try await fetchLiveWindows(credentials: credentials)
            try persistCache(windows, fetchedAt: now())
            return ClaudeQuotaReading(windows: windows, fallback: nil)
        } catch ClaudeUsageError.rateLimited(let retryAfter) {
            cooldownStore.record(duration: retryAfter)
            // The deadline just recorded, so a surface can say when it asks again.
            let until = cooldownStore.read()?.until
            if let stale = cachedWindows(at: now(), maxAge: Self.maxStaleInterval, stale: true) {
                return ClaudeQuotaReading(windows: stale, fallback: .cooldown(until: until))
            }
            throw ClaudeUsageError.cooldownActive(until: until)
        } catch ClaudeUsageError.unauthorized {
            throw ClaudeUsageError.unauthorized
        } catch ClaudeUsageError.expiredCredentials {
            throw ClaudeUsageError.expiredCredentials
        } catch ClaudeUsageError.missingCredentials {
            throw ClaudeUsageError.missingCredentials
        } catch {
            if let stale = cachedWindows(at: now(), maxAge: Self.maxStaleInterval, stale: true) {
                return ClaudeQuotaReading(windows: stale, fallback: .requestFailed)
            }
            throw error
        }
    }

    public static func decodeQuotaWindows(
        _ data: Data,
        providerID: ProviderID = .claudeCode
    ) throws -> [QuotaWindow] {
        let payload = try JSONDecoder().decode(ClaudeUsagePayload.self, from: data)
        var windows = payload.limits?.compactMap { entry in
            quotaWindow(from: entry, providerID: providerID)
        } ?? []

        if windows.isEmpty {
            if let session = payload.fiveHour.flatMap({
                quotaWindow(from: $0, type: .session, providerID: providerID, bucketKey: "five_hour")
            }) {
                windows.append(session)
            }
            if let weekly = payload.sevenDay.flatMap({
                quotaWindow(from: $0, type: .weekly, providerID: providerID, bucketKey: "seven_day")
            }) {
                windows.append(weekly)
            }
        }

        guard !windows.isEmpty else {
            throw ClaudeUsageError.unrecognizedResponse
        }
        if let extra = payload.extraUsage?.window(providerID: providerID) { windows.append(extra) }
        return windows
    }

    private func fetchLiveWindows(credentials: ClaudeUsageCredentials) async throws -> [QuotaWindow] {
        var lastRetryAfter: TimeInterval?

        for attempt in 1...Self.maxAttempts {
            let (data, response) = try await urlSession.data(for: request(accessToken: credentials.accessToken))
            guard let httpResponse = response as? HTTPURLResponse else {
                throw ClaudeUsageError.unexpectedResponse
            }

            switch httpResponse.statusCode {
            case 200..<300:
                // Stamp the observation time here rather than in `decodeQuotaWindows`, which
                // is a pure decoder with no clock.
                let observedAt = now()
                return try Self.decodeQuotaWindows(data, providerID: .claudeCode)
                    .map { $0.withObservedAt(observedAt) }
            case 401:
                Self.logger.warning("oauth usage rejected our credentials (401)")
                throw ClaudeUsageError.unauthorized
            case 429:
                let retryAfter = cooldownStore.retryAfter(from: httpResponse)
                lastRetryAfter = retryAfter
                Self.logger.warning(
                    "oauth usage rate limited (429), retry-after \(retryAfter.map { String(Int($0)) } ?? "unset", privacy: .public)s, attempt \(attempt, privacy: .public)"
                )
                // The server asked for longer than we are willing to wait in-process. Sleeping
                // our 30s ceiling and asking again just hammers an endpoint that already said
                // "back off", which can deepen or extend the very cooldown we're reacting to.
                // Stop now; the caller records the cooldown and serves cache instead.
                if let retryAfter, retryAfter > Self.maxRetrySleepInterval {
                    throw ClaudeUsageError.rateLimited(retryAfter: retryAfter)
                }
                if attempt < Self.maxAttempts {
                    await sleep(min(retryAfter ?? cooldownStore.defaultCooldownInterval, Self.maxRetrySleepInterval))
                }
            default:
                Self.logger.warning("oauth usage returned HTTP \(httpResponse.statusCode, privacy: .public)")
                throw ClaudeUsageError.httpStatus(httpResponse.statusCode)
            }
        }

        throw ClaudeUsageError.rateLimited(retryAfter: lastRetryAfter)
    }

    private func request(accessToken: String) -> URLRequest {
        var request = URLRequest(url: Self.endpointURL)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(UsageHTTPSession.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    private func cachedWindows(at referenceDate: Date, maxAge: TimeInterval, stale: Bool) -> [QuotaWindow]? {
        guard let cache = try? readCache(),
              referenceDate.timeIntervalSince(cache.fetchedAt) <= maxAge else {
            return nil
        }

        let survivors = cache.windows.filter { window in
            guard let resetAt = window.resetAt else { return true }
            return resetAt > referenceDate
        }

        // Refuse a partially-expired cache outright. Dropping expired windows is correct in
        // isolation, but serving what's left is directionally biased: short windows expire
        // first and short windows are the *tight* ones, so the surviving subset always
        // flatters the provider. On 2026-07-27 that turned a cached "session 2% / weekly 0%"
        // into a bare "0%" — which the recommendation engine then read as free capacity.
        // Half a reading is not a reading; report nothing and let the caller say "unavailable".
        guard !survivors.isEmpty, survivors.count == cache.windows.count else { return nil }

        // The cache's own `fetchedAt` is the truth about when these numbers were observed,
        // regardless of what the persisted window says.
        return survivors.map { window in
            let observed = window.withObservedAt(cache.fetchedAt)
            return stale ? Self.staleWindow(from: observed) : observed
        }
    }

    private func persistCache(_ windows: [QuotaWindow], fetchedAt: Date) throws {
        let data = try JSONEncoder.claudeUsageEncoder.encode(CachedQuotaWindows(fetchedAt: fetchedAt, windows: windows))
        try SecureFileWriter.write(data, to: cacheURL)
    }

    private func readCache() throws -> CachedQuotaWindows {
        let data = try Data(contentsOf: cacheURL)
        return try JSONDecoder.claudeUsageDecoder.decode(CachedQuotaWindows.self, from: data)
    }

    private static func quotaWindow(from entry: ClaudeUsageLimitEntry, providerID: ProviderID) -> QuotaWindow? {
        guard let used = entry.percent,
              let resetAt = entry.resetsAt.flatMap(JSONLDateParsing.iso8601) else {
            return nil
        }

        let scopedLabel = entry.scope?.model?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let type: QuotaWindowType
        let label: String?
        let bucketKey: String?

        if entry.group == "session" || entry.kind == "session" {
            type = .session
            label = nil
            bucketKey = entry.kind
        } else if entry.group == "weekly", let scopedLabel, !scopedLabel.isEmpty {
            type = .perModel
            label = scopedLabel
            bucketKey = "\(entry.kind):\(scopedLabel)"
        } else if entry.group == "weekly" {
            type = .weekly
            label = nil
            bucketKey = entry.kind
        } else {
            return nil
        }

        return quotaWindow(
            used: used,
            resetAt: resetAt,
            type: type,
            providerID: providerID,
            label: label,
            bucketKey: bucketKey
        )
    }

    private static func quotaWindow(
        from limit: ClaudeUsageFallbackLimit,
        type: QuotaWindowType,
        providerID: ProviderID,
        bucketKey: String
    ) -> QuotaWindow? {
        guard let used = limit.utilization,
              let resetAt = limit.resetsAt.flatMap(JSONLDateParsing.iso8601) else {
            return nil
        }
        return quotaWindow(used: used, resetAt: resetAt, type: type, providerID: providerID, bucketKey: bucketKey)
    }

    private static func quotaWindow(
        used: Double,
        resetAt: Date,
        type: QuotaWindowType,
        providerID: ProviderID,
        label: String? = nil,
        bucketKey: String? = nil
    ) -> QuotaWindow {
        let clamped = min(100, max(0, used))
        return QuotaWindow(
            providerID: providerID,
            type: type,
            used: clamped,
            limit: 100,
            remaining: max(0, 100 - clamped),
            resetAt: resetAt,
            confidence: .providerReported,
            source: source,
            label: label,
            bucketKey: bucketKey
        )
    }

    private static func staleWindow(from window: QuotaWindow) -> QuotaWindow {
        QuotaWindow(
            providerID: window.providerID,
            type: window.type,
            used: window.used,
            limit: window.limit,
            remaining: window.remaining,
            resetAt: window.resetAt,
            confidence: .estimated,
            source: window.source.contains("(stale)") ? window.source : "\(window.source) (stale)",
            label: window.label,
            bucketKey: window.bucketKey,
            // Preserved deliberately: the `(stale)` suffix is now cosmetic, and
            // `observedAt` is the field consumers should reason about.
            observedAt: window.observedAt,
            windowDuration: window.windowDuration
        )
    }

    private static func defaultStorageURL(filename: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("AIUsageDashboard", isDirectory: true)
            .appendingPathComponent(filename)
    }

    private static let logger = Logger(subsystem: "ai.padzy.tokei", category: "ClaudeUsageClient")

    private static let endpointURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    private static let source = "api.anthropic.com/api/oauth/usage"
    private static let maxAttempts = 3
    static let freshCacheInterval: TimeInterval = 10 * 60
    /// How old a good reading may be and still answer without a request: just under the
    /// 5-minute auto-sync, so every auto-sync reads Anthropic and a reading on screen is never
    /// older than the refresh window (issue #96), while repeated Retry clicks reuse it.
    static let freshReadingInterval: TimeInterval = 270
    /// Ceiling on how old a cached reading may be and still be served at all — shared with
    /// every other usage client, because a week-old Antigravity number was no more useful
    /// than a week-old Claude one.
    private static let maxStaleInterval: TimeInterval = UsageClientPolicy.maxStaleInterval
    private static let maxRetrySleepInterval: TimeInterval = 30
}

private struct ClaudeUsagePayload: Decodable {
    let fiveHour: ClaudeUsageFallbackLimit?
    let sevenDay: ClaudeUsageFallbackLimit?
    let limits: [ClaudeUsageLimitEntry]?
    let extraUsage: ClaudeExtraUsage?

    private enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
        case limits
        case extraUsage = "extra_usage"
    }
}

private struct ClaudeUsageFallbackLimit: Decodable {
    let utilization: Double?
    let resetsAt: String?

    private enum CodingKeys: String, CodingKey {
        case utilization
        case resetsAt = "resets_at"
    }
}

private struct ClaudeUsageLimitEntry: Decodable {
    let kind: String
    let group: String
    let percent: Double?
    let resetsAt: String?
    let scope: ClaudeUsageScope?

    private enum CodingKeys: String, CodingKey {
        case kind
        case group
        case percent
        case resetsAt = "resets_at"
        case scope
    }
}

private struct ClaudeUsageScope: Decodable {
    let model: ClaudeUsageModelScope?
}

private struct ClaudeUsageModelScope: Decodable {
    let displayName: String?

    private enum CodingKeys: String, CodingKey {
        case displayName = "display_name"
    }
}

private struct CachedQuotaWindows: Codable {
    let fetchedAt: Date
    let windows: [QuotaWindow]
}

private extension JSONEncoder {
    static var claudeUsageEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var claudeUsageDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
