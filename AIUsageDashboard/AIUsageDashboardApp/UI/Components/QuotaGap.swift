import Foundation
import AIUsageDashboardCore

/// What a provider's Overview › Quota row says when it has no live reading. Each case is
/// a state a person can act on or ignore; none is a spinner that never ends.
enum QuotaGap: Equatable {
    /// Its live-quota toggle is off: say so, with one action into Settings.
    case networkOff
    /// Toggle on and a sync is running right now.
    case checking
    /// Toggle on, the last sync finished, nothing usable came back; the reason when known.
    case noReading(reason: String?)
    /// No live connector at all: named once on the "no live quota" line, never a bar.
    case noSource

    /// Why a provider with no live reading has none.
    static func classify(
        _ providerID: ProviderID,
        isEnabled: (String) -> Bool,
        isSyncing: Bool,
        reason: String?,
        reportsNoSource: Bool = false,
        claudeStatus: ClaudeStatusLine.Status? = nil
    ) -> QuotaGap {
        if providerID == .claudeCode {
            switch claudeStatus ?? .off {
            case .off: return .networkOff
            case .waiting, .received: return .noReading(reason: "send a message in Claude Code to update plan usage")
            case .reconnect, .unavailable: return .networkOff
            }
        }
        guard let key = ProviderMetadata.liveQuotaEnabledKey(for: providerID) else { return .noSource }
        if !isEnabled(key) { return .networkOff }
        if reportsNoSource { return .noSource }
        // Codex reads local logs when its optional quota probe has nothing; that is not a
        // pending reading, so it joins the no-source line.
        guard ProviderMetadata.showsPendingQuota(for: providerID) else { return .noSource }
        return isSyncing ? .checking : .noReading(reason: reason)
    }

    /// When no row has a reading or status, show "Add a provider" instead of
    /// turned-off/no-source rows (issue #96).
    static func lensIsEmpty(_ rows: [(gap: QuotaGap?, hasStatus: Bool)]) -> Bool {
        rows.allSatisfy { row in
            !row.hasStatus && (row.gap == .noSource || row.gap == .networkOff)
        }
    }

    /// Every account says the provider gave it no quota source (Claude with no usage
    /// credentials): the provider joins the "no live quota source" line, not a pending row.
    static func reportsNoSource(_ snapshot: ProviderSnapshot?) -> Bool {
        let statuses = (snapshot?.accounts ?? []).map(\.quotaStatus)
        return !statuses.isEmpty && statuses.allSatisfy { $0 == .noQuotaSource }
    }

    /// The provider's own account status, in words, when it says why there is no reading.
    static func reason(for snapshot: ProviderSnapshot?) -> String? {
        let statuses = (snapshot?.accounts ?? []).map(\.quotaStatus)
        if statuses.contains(.expiredCredentials) { return "sign-in expired" }
        if statuses.contains(.cooldown) { return "rate-limited, will retry" }
        if statuses.contains(.requestFailed) { return "the request failed" }
        if statuses.contains(.noQuotaSource) { return "the provider returned no quota" }
        return nil
    }
}

extension QuotaGap {
    /// The provider's own account status, in words, when it says why there is no reading.
    static func reason(for snapshot: ProviderSnapshot?) -> String? {
        if snapshot?.providerID == .cursor,
           snapshot?.warnings.contains(where: { $0.message == SharedQuotaPool.superGrokNotice }) == true {
            return "uses the shared SuperGrok pool; turn on Grok usage and sign in to Grok"
        }
        let statuses = (snapshot?.accounts ?? []).map(\.quotaStatus)
        if statuses.contains(.expiredCredentials) { return "sign-in expired" }
        if statuses.contains(.cooldown) { return "rate-limited, will retry" }
        if statuses.contains(.requestFailed) { return "the request failed" }
        if statuses.contains(.noQuotaSource) { return "the provider returned no quota" }
        return nil
    }
}
