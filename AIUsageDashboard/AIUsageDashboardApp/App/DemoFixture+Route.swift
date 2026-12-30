#if DEBUG
import Foundation
import AIUsageDashboardCore

extension DemoFixture {
    /// `-TokeiDemoRoute blocked|long-label|exhausted|stale|one|none`: the same agents with readings that put
    /// "Send work here next" in each of its other states, for proof captures.
    static func routeVariant(_ snapshots: [ProviderSnapshot], now: Date) -> [ProviderSnapshot] {
        guard let variant = UserDefaults.standard.string(forKey: "TokeiDemoRoute") else { return snapshots }
        return snapshots.map { snapshot in
            let windows: [QuotaWindow] = snapshot.quotaWindows.compactMap { window in
                switch variant {
                case "blocked" where snapshot.providerID == .claudeCode:
                    return QuotaWindow(providerID: window.providerID, type: window.type,
                                       used: window.type == .fiveHour ? 95 : 40, limit: 100,
                                       resetAt: now.addingTimeInterval(window.type == .fiveHour ? 7200 : 86_400),
                                       confidence: .providerReported, source: "demo fixture",
                                       label: window.type == .fiveHour ? "5-hour" : nil,
                                       bucketKey: window.bucketKey, observedAt: now)
                case "blocked" where snapshot.providerID == .codex && window.type == .weekly:
                    return QuotaWindow(providerID: window.providerID, type: window.type, used: 50, limit: 100,
                                       resetAt: window.resetAt, confidence: .providerReported,
                                       source: "demo fixture", bucketKey: window.bucketKey, observedAt: now)
                case "exhausted":
                    let used = max(window.used ?? 0, 91 + Double(snapshot.providerID.rawValue.count % 7))
                    return QuotaWindow(providerID: window.providerID, type: window.type, used: used, limit: 100,
                                       remaining: 100 - used, resetAt: window.resetAt, confidence: window.confidence,
                                       source: window.source, label: window.label, bucketKey: window.bucketKey,
                                       observedAt: window.observedAt, windowDuration: window.windowDuration)
                case "stale": return window.withObservedAt(now.addingTimeInterval(-2 * 3_600))
                case "one": return snapshot.providerID == .claudeCode ? window : nil
                case "none": return nil
                default: return window
                }
            }
            return ProviderSnapshot(
                providerID: snapshot.providerID, displayName: snapshot.displayName, authStatus: snapshot.authStatus,
                quotaWindows: windows, todayUsage: snapshot.todayUsage, weekUsage: snapshot.weekUsage,
                monthUsage: snapshot.monthUsage, lifetimeUsage: snapshot.lifetimeUsage, costUsage: snapshot.costUsage,
                warnings: snapshot.warnings, lastSyncedAt: snapshot.lastSyncedAt, dailyTotals: snapshot.dailyTotals,
                hourlyTotals: snapshot.hourlyTotals, dailyModelUsage: snapshot.dailyModelUsage,
                accounts: variant == "two-accounts" && snapshot.providerID == .codex ? (1...2).map { index in
                    ProviderAccountUsage(id: "demo-\(index)", accountID: "demo-\(index)",
                        selector: AccountSelector(env: ["CODEX_HOME": "/tmp"]), label: "Demo \(index)",
                        quotaWindows: windows, todayUsage: snapshot.todayUsage, quotaStatus: .eligible)
                } : variant == "long-label" && snapshot.providerID == .codex ? [
                    ProviderAccountUsage(id: "demo-long", label: "demo-workspace-with-a-very-long-account-label",
                        quotaWindows: windows, todayUsage: snapshot.todayUsage, quotaStatus: .eligible),
                    ProviderAccountUsage(id: "demo-secondary", label: "demo-secondary",
                        quotaWindows: [], todayUsage: .unavailable)
                ] : snapshot.accounts
            )
        }
    }
}
#endif
