import Foundation
import CoreFoundation

/// One allowance that more than one provider draws on, such as the SuperGrok pool that
/// both Grok (CLI, chat) and Cursor's Super plan spend from.
///
/// Each provider that can read the pool tags its window with the pool's `bucketKey`.
/// `deduplicated(_:)` then keeps exactly one copy, so totals, burn, route, alerts and the
/// agent snapshot count the pool once rather than once per provider. Keep the underlying
/// provider readings so a targeted refresh can still fall back to another provider.
public enum SharedQuotaPool {
    public static let grokFamilyMembers = ["Grok", "Grok Bot", "Grok Build"]
    public static let unknownGrokFamilyNotice = "Grok family sharing is unknown; readings kept separate."

    /// Only a JSON boolean establishes sharing. Foundation also bridges 0/1 to Bool,
    /// so check the CF type before casting. nil represents unknown, false separate.
    static func unifiedBillingSignal(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    public static let superGrokBucketKey = "supergrok_pool"
    public static let superGrokLabel = "Grok family pool"
    public static let members = "Grok, Grok Bot, Grok Build"
    public static let unknownNotice = "Tokei can’t tell whether these share one allowance, "
        + "so they are shown separately."

    /// Only explicit legacy credits establish separate allowances. Missing evidence stays unknown.
    public static func disclosure(in snapshots: [ProviderSnapshot]) -> String? {
        let family = snapshots.filter { $0.providerID == .grok || $0.providerID == .cursor }
        guard family.count == 2, family.allSatisfy({ !$0.quotaWindows.isEmpty }) else { return nil }
        let windows = family.flatMap(\.quotaWindows)
        if windows.allSatisfy({ $0.bucketKey == superGrokBucketKey }) { return members }
        if windows.contains(where: { $0.bucketKey == "grok_build_credits" }) { return nil }
        return unknownNotice
    }

    public static var superGrokNotice: String { notice(for: superGrokBucketKey, keptBy: .grok) }

    /// The provider whose row shows each pool when several report it.
    static let owners: [String: ProviderID] = [superGrokBucketKey: .grok]

    static func isShared(_ window: QuotaWindow) -> Bool {
        window.bucketKey.map { owners[$0] != nil } ?? false
    }

    /// Keeps one reading of each shared pool: the owner's when it has a usable one, else
    /// the most recently observed. Every other provider loses that window and gains an
    /// info line naming where the pool is shown. Idempotent; order-preserving.
    public static func deduplicated(_ snapshots: [ProviderSnapshot], now: Date = Date()) -> [ProviderSnapshot] {
        var keeper: [String: ProviderID] = [:]
        for (key, owner) in owners {
            let holders = snapshots.compactMap { snapshot -> (ProviderID, QuotaWindow)? in
                guard let window = snapshot.quotaWindows.first(where: { $0.bucketKey == key }) else { return nil }
                return (snapshot.providerID, window)
            }
            guard holders.count > 1 else { continue }
            let current = holders.filter { _, window in
                isUsable(window, now: now)
            }
            let candidates = current.isEmpty ? holders : current
            if candidates.contains(where: { $0.0 == owner }) {
                keeper[key] = owner
            } else {
                keeper[key] = candidates.max {
                    ($0.1.observedAt ?? .distantPast) < ($1.1.observedAt ?? .distantPast)
                }?.0
            }
        }

        return snapshots.map { snapshot in
            let dropped = Set(keeper.compactMap { key, provider in
                provider != snapshot.providerID && snapshot.quotaWindows.contains { $0.bucketKey == key } ? key : nil
            })
            let hasExpiredReading = snapshot.quotaWindows.contains { isShared($0) && hasReset($0, now: now) }
            guard !dropped.isEmpty || hasExpiredReading else { return snapshot }
            let names = dropped.sorted().map { notice(for: $0, keptBy: keeper[$0]) }
            return snapshot.replacingQuota(
                windows: snapshot.quotaWindows.compactMap { window in
                    guard let key = window.bucketKey, owners[key] != nil else { return window }
                    guard !dropped.contains(key) else { return nil }
                    return SavedSnapshotAging.expiring(window, now: now)
                },
                extraWarnings: names.map { ProviderWarning(message: $0, level: .info) }
            )
        }
    }

    /// Display surfaces can show the canonical pool from the other provider without
    /// giving it a second window in totals or routing. Cursor must have reported or named the pool.
    public static func alternateSuperGrokReading(
        for snapshot: ProviderSnapshot, in snapshots: [ProviderSnapshot], now: Date
    ) -> QuotaWindow? {
        guard !snapshot.quotaWindows.contains(where: {
            $0.bucketKey == superGrokBucketKey && isUsable($0, now: now)
        }) else { return nil }
        let other: ProviderID
        switch snapshot.providerID {
        case .grok: other = .cursor
        case .cursor:
            guard snapshot.warnings.contains(where: { $0.message == superGrokNotice })
            else { return nil }
            other = .grok
        default: return nil
        }
        return snapshots.first(where: { $0.providerID == other })?.quotaWindows.first {
            $0.bucketKey == superGrokBucketKey && isUsable($0, now: now)
        }
    }

    private static func isUsable(_ window: QuotaWindow, now: Date) -> Bool {
        window.confidence != .unavailable && !hasReset(window, now: now)
            && UtilizationEngine.usedPercent(from: window) != nil
    }

    private static func notice(for key: String, keptBy provider: ProviderID?) -> String {
        "Quota: \(key == superGrokBucketKey ? superGrokLabel : key), shared with "
            + "\(displayName(provider)); counted once there."
    }

    private static func hasReset(_ window: QuotaWindow, now: Date) -> Bool {
        window.resetAt.map { $0 <= now } ?? false
    }

    private static func displayName(_ id: ProviderID?) -> String {
        switch id {
        case .grok: return "Grok"
        case .cursor: return "Grok Build"
        case let other?: return other.rawValue
        case nil: return "another provider"
        }
    }
}

extension ProviderSnapshot {
    /// A copy with a different set of quota windows and extra warnings; everything else kept.
    func replacingQuota(windows: [QuotaWindow], extraWarnings: [ProviderWarning]) -> ProviderSnapshot {
        let existing = Set(warnings.map(\.message))
        return ProviderSnapshot(
            providerID: providerID, displayName: displayName, authStatus: authStatus,
            quotaWindows: windows, todayUsage: todayUsage, weekUsage: weekUsage,
            monthUsage: monthUsage, lifetimeUsage: lifetimeUsage, costUsage: costUsage,
            warnings: warnings + extraWarnings.filter { !existing.contains($0.message) },
            lastSyncedAt: lastSyncedAt, dailyTotals: dailyTotals, hourlyTotals: hourlyTotals,
            dailyModelUsage: dailyModelUsage,
            accounts: accounts, headlineAccountID: headlineAccountID,
            dailyCacheReadTotals: dailyCacheReadTotals,
            dailyAllKindTotals: dailyAllKindTotals,
            availability: availability
        )
    }
}
