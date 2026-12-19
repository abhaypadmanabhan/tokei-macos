import Foundation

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
        if seconds < 60 {
            remaining = "less than 1 min"
        } else if seconds < 3_600 {
            remaining = "\(Int(seconds / 60)) min"
        } else if seconds < 86_400 {
            remaining = "\(Int(seconds / 3_600)) h"
        } else {
            remaining = "\(Int(seconds / 86_400)) d"
        }
        return "\(providerName) \(windowName) has \(Int(unusedPercent.rounded()))% left and resets in \(remaining): "
            + "run optional or batch work there first"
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

    public init(since: Date, through: Date, usedPercent: Double?,
                windows: [AgentPaidCapacityWindow], excluded: [String]) {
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
