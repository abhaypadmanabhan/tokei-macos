#if DEBUG
import Foundation
import AIUsageDashboardCore

extension DemoFixture {
    static var isEmpty: Bool {
        UserDefaults.standard.string(forKey: "TokeiProofFixture") == "empty"
    }

    /// Zero activity with live quota readings and a fictional Antigravity failure.
    static func emptySnapshots(now: Date, calendar: Calendar) -> [ProviderSnapshot] {
        let zero = TokenUsage(inputTokens: 0, outputTokens: 0)
        let providers: [(ProviderID, String)] = [
            (.claudeCode, "Claude Code"), (.codex, "Codex"), (.cursor, "Cursor"), (.gemini, "Gemini"),
            (.antigravity, "Antigravity")
        ]
        return providers.map { id, name in
            let failed = id == .antigravity
            let windows = failed ? [] : [window(
                id, .weekly, used: 0, resetIn: 6 * 86_400, duration: 7 * 86_400,
                observed: now, now: now, bucket: "empty_weekly"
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
