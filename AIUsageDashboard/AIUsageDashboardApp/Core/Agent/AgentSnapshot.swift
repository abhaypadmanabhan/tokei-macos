import Foundation

/// A literal process-environment selector for launching a provider under one profile.
/// Values are data, never shell fragments. This type lives beside the public schema because
/// `AgentSnapshot.swift` is also compiled directly into the Foundation-only `tokei` target.
public struct AccountSelector: Codable, Sendable, Equatable {
    public static let allowedEnvironmentKeys: Set<String> = [
        "CLAUDE_CONFIG_DIR", "CODEX_HOME"
    ]

    public let env: [String: String]

    public init(env: [String: String]) {
        self.env = Self.sanitized(env)
    }

    private enum CodingKeys: String, CodingKey { case env }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(env: try container.decode([String: String].self, forKey: .env))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.sanitized(env), forKey: .env)
    }

    private static func sanitized(_ env: [String: String]) -> [String: String] {
        env.filter { key, value in
            Self.allowedEnvironmentKeys.contains(key)
                && !containsControlCharacter(value)
        }
    }

    private static func containsControlCharacter(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    /// Returns a selector only when it is executable for exactly one provider adapter.
    /// Decoded selectors remain historical data; callers must cross this boundary before
    /// publishing or acting on one.
    public func executable(
        forProvider provider: String,
        fileManager: FileManager = .default
    ) -> AccountSelector? {
        let expectedKey: String
        switch provider {
        case "claude_code": expectedKey = "CLAUDE_CONFIG_DIR"
        case "codex": expectedKey = "CODEX_HOME"
        default: return nil
        }
        return executable(environmentKey: expectedKey, fileManager: fileManager)
    }

    private func executable(
        environmentKey: String,
        fileManager: FileManager
    ) -> AccountSelector? {
        guard env.count == 1,
              let path = env[environmentKey],
              !path.isEmpty,
              path.hasPrefix("/"),
              !Self.containsControlCharacter(path)
        else { return nil }

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else { return nil }
        return AccountSelector(env: [environmentKey: path])
    }

    public static func verified(
        environmentKey: String,
        root: URL,
        fileManager: FileManager = .default
    ) -> AccountSelector? {
        guard allowedEnvironmentKeys.contains(environmentKey), root.isFileURL else { return nil }
        let candidate = AccountSelector(env: [environmentKey: root.standardizedFileURL.path])
        return candidate.executable(environmentKey: environmentKey, fileManager: fileManager)
    }
}

/// The public, versioned quota snapshot Tokei exposes to orchestrating agents
/// (issue #57). It is deliberately **decoupled from the internal stores**: a stable
/// machine-readable contract that the `tokei` helper reads and that the
/// `AgentSnapshotWriter` produces after every refresh.
///
/// SECURITY INVARIANT (docs/08): percentages, token counts, timestamps, bounded status
/// codes, opaque account IDs, human labels, local profile paths and allowlisted process
/// environment selectors are allowed. Never credentials, tokens, cookies, bearers, emails,
/// raw provider identities, arbitrary diagnostics or provider responses.
///
/// The same source file is compiled into the Core framework (so the writer can
/// produce it) and directly into the `tokei` CLI target (so it can decode it without
/// linking the whole app framework). It therefore depends on Foundation only.
public struct AgentSnapshot: Codable, Sendable, Equatable {
    /// Bump when a field changes shape in a non-additive way. Readers should tolerate
    /// unknown newer versions by reading what they understand.
    public static let currentSchemaVersion = 1

    /// Snapshots older than this (relative to the reader's clock) are reported as
    /// `stale`. Covers both "app not running" and "app running but hasn't refreshed
    /// recently" — both collapse to "`generatedAt` is old".
    public static let stalenessThreshold: TimeInterval = 600 // 10 minutes

    public let schemaVersion: Int
    /// When the app wrote this snapshot (UTC).
    public let generatedAt: Date
    public let providers: [AgentProvider]
    /// Cross-plan utilization 0…100 (peak-per-provider, averaged) — nil when no
    /// provider reported usable quota.
    public let aggregateUtilizationPercent: Double?
    public let recommendation: AgentRecommendation?
    /// Optional additive v1 burn signals. Feature-detect when reading older snapshots.
    public let burn: AgentBurn?
    /// Additive v1 ranked flat-rate plans. Absent in snapshots from older apps.
    public let route: AgentRoute?
    public var paidCapacityUsed: AgentPaidCapacityUsed?

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, generatedAt, providers, aggregateUtilizationPercent, recommendation, burn, route, stale, ageSeconds
        case paidCapacityUsed = "paid_capacity_used"
    }

    /// Reader-computed, **omitted on disk** (the writer never sets them). The `tokei`
    /// helper populates these when emitting a response so agents never treat old data
    /// as live. See `withStaleness(asOf:)`.
    ///
    /// SCOPE: this measures **only how long ago the app wrote this file** — nothing about
    /// the age of the readings inside it. A snapshot written seconds ago (`stale: false`)
    /// can carry hour-old provider numbers. For per-reading freshness use
    /// `AgentWindow.observedAt`; the two answer different questions and are not
    /// interchangeable.
    public var stale: Bool?
    public var ageSeconds: Int?

    public init(
        schemaVersion: Int = AgentSnapshot.currentSchemaVersion,
        generatedAt: Date,
        providers: [AgentProvider],
        aggregateUtilizationPercent: Double?,
        recommendation: AgentRecommendation?,
        stale: Bool? = nil,
        ageSeconds: Int? = nil,
        burn: AgentBurn? = nil,
        route: AgentRoute? = nil,
        paidCapacityUsed: AgentPaidCapacityUsed? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.providers = providers
        self.aggregateUtilizationPercent = aggregateUtilizationPercent
        self.recommendation = recommendation
        self.stale = stale
        self.ageSeconds = ageSeconds
        self.burn = burn
        self.route = route
        self.paidCapacityUsed = paidCapacityUsed
    }
}

/// One provider's public usage — percentages, a token count, and timestamps only.
public struct AgentProvider: Codable, Sendable, Equatable {
    /// Stable machine id (`ProviderID.rawValue`, e.g. `"claude_code"`).
    public let id: String
    public let displayName: String
    public let windows: [AgentWindow]
    /// Tokens of new work today: input + output + cache writes + reasoning. Cache reads are
    /// not counted here (issue #80); they are in `cacheReadTokensToday`.
    public let tokensToday: Int?
    /// Cache-read tokens today, kept apart from `tokensToday`. Absent when unknown.
    public let cacheReadTokensToday: Int?
    /// When this provider last synced (UTC), if known.
    public let lastUpdated: Date?
    /// Per-account breakdown, for providers where one machine can hold several signed-in
    /// accounts. Absent (not empty)
    /// for single-account providers, so existing readers see no change.
    ///
    /// `windows` and `tokensToday` above stay the provider-level view: tokens are the
    /// **sum** across accounts, quota is the account with the **most headroom** (work can
    /// be pointed at whichever account you like). Use this array to pick one.
    public let accounts: [AgentAccount]?
    /// Stable account identity whose windows are projected into `windows`.
    public let headlineAccountID: String?
    public let planLabel: String?

    public init(
        id: String,
        displayName: String,
        windows: [AgentWindow],
        tokensToday: Int?,
        lastUpdated: Date?,
        accounts: [AgentAccount]? = nil,
        headlineAccountID: String? = nil,
        cacheReadTokensToday: Int? = nil,
        planLabel: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.windows = windows
        self.tokensToday = tokensToday
        self.cacheReadTokensToday = cacheReadTokensToday
        self.lastUpdated = lastUpdated
        self.accounts = accounts
        self.headlineAccountID = headlineAccountID
        self.planLabel = planLabel
    }
}

/// One signed-in account within a provider. Same security invariant as the rest of this
/// schema: percentages, token counts, and a label — never a credential. The `id` is the
/// account's legacy profile path remains in `id`; stable provider identity is in `accountID`.
public struct AgentAccount: Codable, Sendable, Equatable {
    /// Config-directory path identifying the account (e.g. `/Users/me/.claude-account-1`).
    public let id: String
    /// Short label, e.g. `"default"` or `"account-1"`.
    public let label: String
    public let windows: [AgentWindow]
    public let tokensToday: Int?
    public let accountID: String?
    public let selector: AccountSelector?
    public let quota: AgentAccountQuota?

    public init(
        id: String,
        label: String,
        windows: [AgentWindow],
        tokensToday: Int?,
        accountID: String? = nil,
        selector: AccountSelector? = nil,
        quota: AgentAccountQuota? = nil
    ) {
        self.id = id
        self.label = label
        self.windows = windows
        self.tokensToday = tokensToday
        self.accountID = accountID
        self.selector = selector
        self.quota = quota
    }
}

/// Bounded account quota summary. `status` is one of `AccountQuotaStatus`'s raw values;
/// this Foundation-only schema intentionally does not import the Core model enum.
public struct AgentAccountQuota: Codable, Sendable, Equatable {
    public let status: String
    public let usedPercent: Double?
    public let headroomPercent: Double?
    public let bindingWindowIndex: Int?
    public let validUntil: Date?
    /// Kept optional for the original additive-v1 fixture; no arbitrary diagnostics enter it.
    public let reasonCode: String?

    public var plainReasonCode: String? {
        reasonCode.map { ["no_quota_reading", "untrusted_reading"].contains($0) ? $0 : "untrusted_reading" }
    }

    public init(
        status: String,
        usedPercent: Double? = nil,
        headroomPercent: Double? = nil,
        bindingWindowIndex: Int? = nil,
        validUntil: Date? = nil,
        reasonCode: String? = nil
    ) {
        self.status = status
        self.usedPercent = usedPercent
        self.headroomPercent = headroomPercent
        self.bindingWindowIndex = bindingWindowIndex
        self.validUntil = validUntil
        self.reasonCode = reasonCode
    }
}

/// A single quota window as a percentage gauge.
public struct AgentWindow: Codable, Sendable, Equatable {
    /// `QuotaWindowType.rawValue` — `fiveHour | weekly | monthly | credits | perModel | …`.
    public let type: String
    /// Fraction of this window's ceiling consumed, 0…100.
    public let usedPercent: Double
    /// When the window's budget refills (UTC), if the provider reports it.
    public let resetsAt: Date?
    /// How trustworthy the number is: `official | local_estimate | unavailable`.
    /// Agents must not treat `local_estimate`/`unavailable` as hard limits.
    public let confidence: String
    /// Where the reading came from (diagnostic label, e.g. `"oauth_usage_api"`).
    public let source: String
    /// When this reading was actually taken (UTC), when the provider reports it.
    ///
    /// Agents should judge freshness from this, not from `AgentSnapshot.stale` — that
    /// flag only says how long ago *the app wrote the file*, so a snapshot can be
    /// seconds old (`stale: false`) and still carry hour-old readings. A number whose
    /// `observedAt` is far in the past is absence of data, not a low utilization.
    public let observedAt: Date?
    public let label: String?
    public let bucketKey: String?
    public let windowSeconds: TimeInterval?
    public let pace: AgentWindowPace?
    public let forecast: AgentWindowForecast?

    public init(
        type: String,
        usedPercent: Double,
        resetsAt: Date?,
        confidence: String,
        source: String,
        observedAt: Date? = nil,
        label: String? = nil,
        bucketKey: String? = nil,
        windowSeconds: TimeInterval? = nil,
        pace: AgentWindowPace? = nil,
        forecast: AgentWindowForecast? = nil
    ) {
        self.type = type
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.confidence = confidence
        self.source = source
        self.observedAt = observedAt
        self.label = label
        self.bucketKey = bucketKey
        self.windowSeconds = windowSeconds
        self.pace = pace
        self.forecast = forecast
    }
}

/// Optional additive v1 fields; old snapshots decode without them.
public struct AgentWindowPace: Codable, Sendable, Equatable {
    public let state: String
    public let elapsedPercent: Double
    public let deltaPoints: Double

    public init(state: String, elapsedPercent: Double, deltaPoints: Double) {
        self.state = state
        self.elapsedPercent = elapsedPercent
        self.deltaPoints = deltaPoints
    }
}

public struct AgentWindowForecast: Codable, Sendable, Equatable {
    /// Open string vocabulary so an older helper can relay a future forecast kind.
    public let kind: String
    public let runsOutAt: Date?

    public init(kind: String, runsOutAt: Date? = nil) {
        self.kind = kind
        self.runsOutAt = runsOutAt
    }
}

/// A routing hint for an orchestrator deciding which tool to delegate to. Reuses the
/// least-filled-provider idea behind the human-facing "Route work here" chip (#37).
public struct AgentRecommendation: Codable, Sendable, Equatable {
    /// Provider id to prefer (least-utilized), or nil when there isn't enough signal.
    public let routeTo: String?
    /// Provider ids to avoid (utilization at/over the avoid threshold).
    public let avoid: [String]
    /// Human-readable justification.
    public let reason: String
    public let target: AgentRecommendationTarget?
    public let avoidAccounts: [AgentAccountReference]?
    public let validUntil: Date?

    public var plainReason: String {
        // At most one clause per provider plus the target; each clause is bounded.
        let clauses = reason.components(separatedBy: "; ")
        return clauses.count <= 9 && clauses.allSatisfy { AgentBurnWindow.isPlainText($0, maximumLength: 160) } ? reason
            : "Routing details are unavailable. Refresh Tokei before choosing work."
    }

    public init(
        routeTo: String?,
        avoid: [String],
        reason: String,
        target: AgentRecommendationTarget? = nil,
        avoidAccounts: [AgentAccountReference]? = nil,
        validUntil: Date? = nil
    ) {
        self.routeTo = routeTo
        self.avoid = avoid
        self.reason = reason
        self.target = target
        self.avoidAccounts = avoidAccounts
        self.validUntil = validUntil
    }
}

public struct AgentRecommendationTarget: Codable, Sendable, Equatable {
    public let provider: String
    public let accountID: String
    public let selector: AccountSelector?

    public init(provider: String, accountID: String, selector: AccountSelector?) {
        self.provider = provider
        self.accountID = accountID
        self.selector = selector
    }
}

public struct AgentAccountReference: Codable, Sendable, Equatable {
    public let provider: String
    public let accountID: String

    public init(provider: String, accountID: String) {
        self.provider = provider
        self.accountID = accountID
    }
}

// MARK: - Location & coding (shared by writer and reader so they never drift)

public extension AgentSnapshot {
    static let defaultDirectoryName = "AIUsageDashboard"
    static let defaultFileName = "agent-snapshot.json"

    /// `~/Library/Application Support/AIUsageDashboard/agent-snapshot.json`.
    /// Same app-support idiom `UsageStore`/`QuotaSeriesStore` use, so the helper and
    /// the app agree on the path without sharing code across the target boundary.
    static func defaultFileURL(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return base
            .appendingPathComponent(defaultDirectoryName, isDirectory: true)
            .appendingPathComponent(defaultFileName, isDirectory: false)
    }

    /// Canonical encoder — ISO8601 dates, stable key order, compact. Matches
    /// the house style in `QuotaSeriesStore`/`CooldownStore`.
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    /// Canonical decoder — must mirror `makeEncoder()`'s date strategy.
    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

// MARK: - Staleness (reader-side; pure, clock-injected for testability)

public extension AgentSnapshot {
    /// Seconds between `generatedAt` and `now`, never negative (a clock skew that
    /// puts `generatedAt` in the future reads as age 0, not "fresh forever").
    func age(asOf now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(generatedAt))
    }

    func isStale(asOf now: Date, threshold: TimeInterval = AgentSnapshot.stalenessThreshold) -> Bool {
        age(asOf: now) > threshold
    }

    /// A copy with the reader-computed `stale`/`ageSeconds` fields populated. Callers
    /// emit this (not the raw on-disk value) so a stale snapshot is never served silently.
    func withStaleness(asOf now: Date, threshold: TimeInterval = AgentSnapshot.stalenessThreshold) -> AgentSnapshot {
        var copy = self
        copy.ageSeconds = Int(age(asOf: now).rounded())
        copy.stale = age(asOf: now) > threshold
        return copy
    }

    /// Drops only executable routing fields after their account decision expires.
    /// Historical windows and avoid information remain intact; this helper never re-ranks.
    func withRecommendationValidity(asOf now: Date) -> AgentSnapshot {
        guard let recommendation else { return self }
        let replacement: AgentRecommendation
        if let validUntil = recommendation.validUntil, now > validUntil {
            replacement = AgentRecommendation(
                routeTo: nil,
                avoid: recommendation.avoid,
                reason: recommendation.reason + "; recommendation expired",
                target: nil,
                avoidAccounts: recommendation.avoidAccounts,
                validUntil: validUntil
            )
        } else if let target = recommendation.target,
                  target.selector?.executable(forProvider: target.provider) == nil {
            replacement = AgentRecommendation(
                routeTo: recommendation.routeTo,
                avoid: recommendation.avoid,
                reason: recommendation.reason,
                target: nil,
                avoidAccounts: recommendation.avoidAccounts,
                validUntil: recommendation.validUntil
            )
        } else if recommendation.validUntil == nil, recommendation.target != nil {
            // Legacy provider advice had no expiry. Preserve it, but never expose an
            // unbounded executable account target.
            replacement = AgentRecommendation(
                routeTo: recommendation.routeTo,
                avoid: recommendation.avoid,
                reason: recommendation.reason,
                target: nil,
                avoidAccounts: recommendation.avoidAccounts,
                validUntil: nil
            )
        } else {
            return self
        }
        return AgentSnapshot(
            schemaVersion: schemaVersion,
            generatedAt: generatedAt,
            providers: providers,
            aggregateUtilizationPercent: aggregateUtilizationPercent,
            recommendation: replacement,
            stale: stale,
            ageSeconds: ageSeconds,
            burn: burn,
            route: route,
            paidCapacityUsed: paidCapacityUsed
        )
    }
}

// MARK: - Shared formatting (used by both AgentRecommendationEngine and StatusFormatting,
// which independently reimplemented this bucketing — kept here since this file is the one
// already compiled into both the Core framework and the `tokei` CLI target)

public extension AgentSnapshot {
    /// Compact "3h" / "12m" / "<1m" for a positive duration. Callers own how to handle a
    /// non-positive interval (omit the clause vs. show "now") since that's caller-specific.
    static func compactDuration(_ interval: TimeInterval) -> String {
        if interval >= 3600 { return "\(Int(interval / 3600))h" }
        if interval >= 60 { return "\(Int(interval / 60))m" }
        return "<1m"
    }
}


/// Foundation-only projection: no game engine or app framework is linked into the helper.
public struct AgentBurn: Codable, Sendable, Equatable {
    public let expiring: [AgentBurnWindow]
    public let streak: AgentBurnStreak?
    public let today: AgentBurnToday?

    public init(expiring: [AgentBurnWindow], streak: AgentBurnStreak? = nil, today: AgentBurnToday? = nil) {
        self.expiring = expiring
        self.streak = streak
        self.today = today
    }

    /// A saved opportunity stops being actionable when its reset or reading expires.
    public func opportunities(asOf now: Date) -> [AgentBurnWindow] {
        expiring.filter { window in
            guard window.resetAt > now,
                  ["session", "fiveHour", "daily", "weekly", "monthly"].contains(window.type),
                  window.usedPercent.isFinite, (0...75).contains(window.usedPercent),
                  window.unusedPercent.isFinite,
                  abs(window.unusedPercent - (100 - window.usedPercent)) < 0.01 else { return false }
            if let observed = window.observedAt {
                return (-60...1_800).contains(now.timeIntervalSince(observed))
            }
            return true
        }.sorted { $0.resetAt < $1.resetAt }
    }
}

public struct AgentBurnWindow: Codable, Sendable, Equatable {
    public let provider: String
    public let providerName: String
    public let accountID: String?
    public let type: String
    public let label: String?
    public let usedPercent: Double
    public let unusedPercent: Double
    public let resetAt: Date
    public let observedAt: Date?

    public init(provider: String, providerName: String, accountID: String? = nil,
                type: String, label: String? = nil, usedPercent: Double, unusedPercent: Double,
                resetAt: Date, observedAt: Date? = nil) {
        self.provider = provider
        self.providerName = providerName
        self.accountID = accountID
        self.type = type
        self.label = label
        self.usedPercent = usedPercent
        self.unusedPercent = unusedPercent
        self.resetAt = resetAt
        self.observedAt = observedAt
    }

    public var windowName: String {
        if let label, Self.isPlainLabel(label) { return label }
        switch type {
        case "fiveHour": return "5-hour window"
        case "session": return "session window"
        case "daily": return "daily window"
        case "weekly": return "weekly window"
        case "monthly": return "monthly window"
        default: return "plan window"
        }
    }

    /// Provider-supplied labels reach a terminal and an agent's context through `advice`,
    /// so only short plain text is used; anything else (control codes, newlines, long
    /// prose) falls back to the window type's name.
    public static func isPlainLabel(_ label: String) -> Bool {
        isPlainText(label, maximumLength: 48)
    }

    public static func isPlainText(_ label: String, maximumLength: Int) -> Bool {
        let allowed = CharacterSet.alphanumerics.union(.nonBaseCharacters)
            .union(CharacterSet(charactersIn: " -_.,()/%+:'"))
        return !label.isEmpty && label.unicodeScalars.count <= maximumLength
            && label.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    public func advice(asOf now: Date) -> String {
        let seconds = max(0, resetAt.timeIntervalSince(now))
        let remaining: String
        if seconds < 60 { remaining = "less than 1 min" }
        else if seconds < 3_600 { remaining = "\(Int(seconds / 60)) min" }
        else if seconds < 86_400 { remaining = "\(Int(seconds / 3_600)) h" }
        else { remaining = "\(Int(seconds / 86_400)) d" }
        return "\(providerName) \(windowName) has \(Int(unusedPercent.rounded()))% left and resets in \(remaining): run optional or batch work there first"
    }
}

public struct AgentBurnStreak: Codable, Sendable, Equatable {
    public let current: Int
    public let todayHit: Bool
    public init(current: Int, todayHit: Bool) { self.current = current; self.todayHit = todayHit }
}

public struct AgentBurnToday: Codable, Sendable, Equatable {
    public let valueUSD: Double?
    public let goal: AgentBurnGoal?
    public let progress: Double?
    public init(valueUSD: Double?, goal: AgentBurnGoal?, progress: Double?) {
        self.valueUSD = valueUSD
        self.goal = goal
        self.progress = progress
    }
}

public struct AgentBurnGoal: Codable, Sendable, Equatable {
    public let unit: String
    public let target: Double
    public init(unit: String, target: Double) { self.unit = unit; self.target = target }
}

extension AgentSnapshot {
    /// Quota metadata can contain vendor-provided text. Keep known credential
    /// shapes and control characters outside the serialized snapshot.
    static func publicQuotaText(_ value: String?) -> String? {
        let credential = #"(?i)\b(?:bearer|cookie|authorization|sk[-_]|gh[pousr]_|github_pat_|eyJ[a-z0-9_-]+\.)"#
            + #"|[a-z0-9_+/=]{40,}"#
        guard let value, !value.isEmpty, value.utf8.count <= 160,
              value.range(of: credential, options: .regularExpression) == nil,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }
}

/// Seven-day observed paid-plan utilization. Unknown percentages encode as null.
public struct AgentPaidCapacityUsed: Codable, Sendable, Equatable {
    public let since: Date
    public let through: Date
    public let usedPercent: Double?
    public let windows: [AgentPaidCapacityWindow]
    public let excluded: [String]

    enum CodingKeys: String, CodingKey {
        case since, through, windows, excluded
        case usedPercent = "used_percent"
    }

    public init(since: Date, through: Date, usedPercent: Double?, windows: [AgentPaidCapacityWindow], excluded: [String]) {
        self.since = since
        self.through = through
        self.usedPercent = usedPercent
        self.windows = windows
        self.excluded = excluded
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(since, forKey: .since)
        try container.encode(through, forKey: .through)
        try container.encode(usedPercent, forKey: .usedPercent)
        try container.encode(windows, forKey: .windows)
        try container.encode(excluded, forKey: .excluded)
    }
}

public struct AgentPaidCapacityWindow: Codable, Sendable, Equatable {
    public let provider: String
    public let plan: String
    public let window: String
    public let bucket: String
    public let usedPercent: Double?
    public let readings: [AgentPaidCapacityReading]

    enum CodingKeys: String, CodingKey {
        case provider, plan, window, bucket, readings
        case usedPercent = "used_percent"
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(provider, forKey: .provider)
        try container.encode(plan, forKey: .plan)
        try container.encode(window, forKey: .window)
        try container.encode(bucket, forKey: .bucket)
        try container.encode(usedPercent, forKey: .usedPercent)
        try container.encode(readings, forKey: .readings)
    }
}

public struct AgentPaidCapacityReading: Codable, Sendable, Equatable {
    public let usedPercent: Double
    public let sampledAt: Date
    public let resetAt: Date?

    enum CodingKeys: String, CodingKey {
        case usedPercent = "used_percent"
        case sampledAt = "sampled_at"
        case resetAt = "reset_at"
    }
}
