import Foundation
import AIUsageDashboardCore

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
