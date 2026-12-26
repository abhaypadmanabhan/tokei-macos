import Foundation

/// Eligibility for the one-off loss-of-readings warning. History alone never
/// opts a disabled connector or a routing opt-out back in.
enum UnreadableMorning {
    static let body = "Tokei can't read your plans this morning. Open Tokei to see which one needs attention."

    static func eligible(_ snapshots: [ProviderSnapshot], defaults: UserDefaults) -> [ProviderSnapshot] {
        let excluded = RoutingPreferences.excludedProviders(in: defaults)
        return snapshots.filter { !excluded.contains($0.providerID) && liveEnabled($0.providerID, defaults: defaults) }
    }

    static func liveEnabled(_ provider: ProviderID, defaults: UserDefaults) -> Bool {
        let key: String
        switch provider {
        case .codex: return defaults.object(forKey: CodexProvider.liveQuotaEnabledKey) as? Bool ?? true
        case .cursor: key = "cursorNetworkUsageEnabled"
        case .antigravity: key = "antigravityOnlineQuotaEnabled"
        case .grok: key = GrokProvider.networkUsageEnabledKey
        case .copilot: key = OfficialSignIn.githubBilling.liveEnabledKey
        case .opencode: key = OfficialSignIn.opencodeGo.liveEnabledKey
        default: return true // Claude status-line and local connectors have no live switch.
        }
        return defaults.bool(forKey: key)
    }

    static func hasRecentPlan(_ snapshots: [ProviderSnapshot], samples: [QuotaSample], now: Date) -> Bool {
        let since = now.addingTimeInterval(-14 * 86_400)
        let providers = Set(snapshots.map(\.providerID))
        if samples.contains(where: {
            providers.contains($0.providerID)
                && [.session, .fiveHour, .daily, .weekly, .monthly].contains($0.windowType)
                && $0.sampledAt >= since && $0.sampledAt <= now && $0.limit.isFinite && $0.limit > 0
                && $0.usedPercent.isFinite && (0...100).contains($0.usedPercent)
        }) { return true }
        return snapshots.contains { snapshot in
            let windows = snapshot.accounts.map { $0.flatMap(\.quotaWindows) } ?? snapshot.quotaWindows
            return windows.contains {
                RoutePlan.isPlanWindow($0) && $0.confidence == .providerReported
                    && UtilizationEngine.usedPercent(from: $0) != nil
                    && ($0.observedAt.map { $0 >= since && $0 <= now } ?? false)
            }
        }
    }
}
