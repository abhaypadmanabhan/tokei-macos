#if DEBUG
import Foundation
import AIUsageDashboardCore

extension DemoFixture {
    static func unknownSharingSnapshots(
        _ snapshots: [ProviderSnapshot], now: Date, resetAnchor: Date? = nil
    ) -> [ProviderSnapshot] {
        snapshots.map { snapshot in
            let isGrok = snapshot.providerID == .grok
            guard isGrok || snapshot.providerID == .cursor else { return snapshot }
            return ProviderSnapshot(
                providerID: snapshot.providerID, displayName: isGrok ? "Grok" : "Grok Build",
                authStatus: .authenticated,
                quotaWindows: [QuotaWindow(
                    providerID: snapshot.providerID, type: .weekly, used: isGrok ? 33 : 21, limit: 100,
                    resetAt: (resetAnchor ?? now).addingTimeInterval(86_400), confidence: .providerReported,
                    source: "demo fixture", label: "Grok Build credits",
                    bucketKey: isGrok ? "grok_build_credits" : "cursor_auto",
                    observedAt: now, windowDuration: 7 * 86_400
                )], todayUsage: .unavailable, weekUsage: .unavailable,
                warnings: [ProviderWarning(message: SharedQuotaPool.unknownGrokFamilyNotice, level: .info)],
                lastSyncedAt: now
            )
        }
    }

    static var isActive: Bool {
        UserDefaults.standard.string(forKey: "TokeiProofFixture")
            .map { [launchValue, "empty"].contains($0) } ?? false
    }

    static var isEmpty: Bool {
        UserDefaults.standard.string(forKey: "TokeiProofFixture") == "empty"
    }

    /// Zero activity with live quota readings and a fictional Antigravity failure.
    static func emptySnapshots(now: Date, calendar: Calendar, resetAnchor: Date? = nil) -> [ProviderSnapshot] {
        let zero = TokenUsage(inputTokens: 0, outputTokens: 0, confidence: .exact)
        let providers: [(ProviderID, String)] = [
            (.claudeCode, "Claude Code"), (.codex, "Codex"), (.cursor, "Grok Build"), (.gemini, "Gemini"),
            (.antigravity, "Antigravity")
        ]
        return providers.map { id, name in
            let failed = id == .antigravity
            let windows: [QuotaWindow] = failed ? [] : [QuotaWindow(
                providerID: id, type: .weekly, used: 0, limit: 100, remaining: 100,
                resetAt: (resetAnchor ?? now).addingTimeInterval(6 * 86_400), confidence: .providerReported,
                source: "demo fixture", bucketKey: "empty_weekly", observedAt: now,
                windowDuration: 7 * 86_400
            )]
            return ProviderSnapshot(
                providerID: id, displayName: name, authStatus: .authenticated,
                quotaWindows: windows, todayUsage: zero, weekUsage: zero,
                warnings: failed ? [ProviderWarning(message: "Couldn't reach Antigravity.", level: .warning)] : [],
                lastSyncedAt: now, dailyTotals: [calendar.startOfDay(for: now): 0],
                accounts: [ProviderAccountUsage(
                    id: "demo", label: "default", quotaWindows: windows, todayUsage: zero,
                    quotaStatus: failed ? .requestFailed : .eligible
                )]
            )
        }
    }

}
#endif
