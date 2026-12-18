import Foundation
import Security

/// The only usage data shared with WidgetKit. No accounts, logs or credentials cross the boundary.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    struct Usage: Codable, Equatable, Sendable {
        let todayTokens: Int?
        let todayUSD: Double?
        let sevenDayTokens: [Int]?
        let topModel: String?
        let isEstimated: Bool
        let observedAt: Date
        let day: Date
    }

    enum IssueKind: String, Codable, Sendable { case signIn, unreachable, cooldown, cache }

    struct Issue: Codable, Equatable, Sendable {
        let kind: IssueKind
        let provider: String?
    }

    public static let kind = "AIUsageDashboardWidget"
    public static let urlScheme = "tokei-widget-dev"
    static let appGroup = "A47GG9FV27.ai.padzy.tokei.widgetdev"
    static let filename = "widget-usage-v1.json"
    static let empty = Self(usage: nil, issue: nil, showingSavedUsage: false)
    static let unavailable = Self(usage: nil, issue: Issue(kind: .cache, provider: nil), showingSavedUsage: false)
    static let staleInterval: TimeInterval = 300
    static let lowPowerStaleInterval: TimeInterval = 1800

    let usage: Usage?
    let issue: Issue?
    let showingSavedUsage: Bool
    /// Used to discard cached totals when a provider's visibility changes.
    var hiddenProviders: Set<String> = []

    func staleDate(lowPower: Bool) -> Date? {
        usage?.observedAt.addingTimeInterval(lowPower ? Self.lowPowerStaleInterval : Self.staleInterval)
    }

    /// `-TokeiWidgetProofState live|stale|failure|empty`. Release never reads the argument
    /// and contains none of the fixture data. Kept callable so Release exclusion is testable.
    public static func proofSnapshot(now: Date) -> Self? {
        #if DEBUG
        guard let state = UserDefaults.standard.string(forKey: "TokeiWidgetProofState"),
              ["live", "stale", "failure", "empty"].contains(state) else { return nil }
        if state == "empty" { return .empty }
        let age = state == "stale" ? max(staleInterval, lowPowerStaleInterval) + 1 : 0
        let usage = Usage(
            todayTokens: 12_400_000, todayUSD: 3.68,
            sevenDayTokens: [2_100_000, 9_200_000, 5_400_000, 10_800_000, 8_900_000, 6_100_000, 12_400_000],
            topModel: "claude-sonnet-4-6", isEstimated: false,
            observedAt: now.addingTimeInterval(-age), day: Calendar.current.startOfDay(for: now)
        )
        return Self(
            usage: usage, issue: state == "failure" ? Issue(kind: .unreachable, provider: "Claude Code") : nil,
            showingSavedUsage: state == "failure"
        )
        #else
        return nil
        #endif
    }

    func isStale(at date: Date, lowPower: Bool) -> Bool {
        guard let staleDate = staleDate(lowPower: lowPower) else { return false }
        return showingSavedUsage || date >= staleDate
    }

    func isUsageDay(at date: Date, calendar: Calendar = .current) -> Bool {
        usage.map { calendar.isDate($0.day, inSameDayAs: date) } ?? false
    }

    /// Request a background WidgetKit reload for transitions. Ordinary count changes
    /// remain on disk for the next timeline refresh.
    public func needsImmediateReload(after previous: Self?) -> Bool {
        guard let previous else { return true }
        return issue != previous.issue
            || showingSavedUsage != previous.showingSavedUsage
            || (usage == nil) != (previous.usage == nil)
            || hiddenProviders != previous.hiddenProviders
    }

    public static var cacheURL: URL? {
        // On macOS a non-sandboxed process can get a URL it cannot actually access.
        // Skip the lookup when the process has no matching app group entitlement.
        let entitlement = "com.apple.security.application-groups" as CFString
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, entitlement, nil)
                as? [String], groups.contains(appGroup) else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent(filename, isDirectory: false)
    }

    public static func read(from url: URL?) -> Self {
        guard let url else { return .unavailable }
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return .empty
        } catch {
            return .unavailable
        }
    }

    public func write(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
