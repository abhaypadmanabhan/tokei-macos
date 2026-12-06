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
    public static let urlScheme = "tokei-usage"
    static let appGroup = "A47GG9FV27.ai.padzy.tokei"
    static let filename = "widget-usage-v1.json"
    static let empty = Self(usage: nil, issue: nil, showingSavedUsage: false)
    static let unavailable = Self(usage: nil, issue: Issue(kind: .cache, provider: nil), showingSavedUsage: false)

    let usage: Usage?
    let issue: Issue?
    let showingSavedUsage: Bool
    /// Used to discard cached totals when a provider's visibility changes.
    var hiddenProviders: Set<String> = []

    func staleDate(lowPower: Bool) -> Date? {
        usage?.observedAt.addingTimeInterval(lowPower ? 1800 : 300)
    }

    func isStale(at date: Date, lowPower: Bool) -> Bool {
        guard let staleDate = staleDate(lowPower: lowPower) else { return false }
        return showingSavedUsage || date >= staleDate
    }

    func isUsageDay(at date: Date, calendar: Calendar = .current) -> Bool {
        usage.map { calendar.isDate($0.day, inSameDayAs: date) } ?? false
    }

    public static var cacheURL: URL? {
        // On macOS a non-sandboxed process can get a URL it cannot actually access.
        // Skip the lookup in builds without the entitlement, including ad-hoc builds.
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
