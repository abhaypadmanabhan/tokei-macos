import Foundation

protocol QuotaCooldownReporting: Sendable {
    func quotaRetryDeadline() async -> Date?
}

/// A provider failure crosses into the saved snapshot as a status and deadline only.
/// Error bodies and credential-bearing descriptions never enter this presentation state.
struct QuotaFetchState: Sendable {
    var status: AccountQuotaStatus = .unknown
    var retryAt: Date?

    init(status: AccountQuotaStatus = .unknown, retryAt: Date? = nil) {
        self.status = status
        self.retryAt = retryAt
    }

    init(error: Error, now: Date) {
        status = .requestFailed
        switch error {
        case GeminiUsageError.notAuthenticated, GeminiUsageError.tokenRefreshUnavailable,
             GrokBillingError.notSignedIn, GrokBillingError.loginExpired,
             OfficialUsageError.missingCredential, OfficialUsageError.unauthorized:
            status = .expiredCredentials
        case GeminiUsageError.cooldownActive(let until):
            status = .cooldown
            retryAt = until
        case CursorUsageError.rateLimited(let interval), GrokBillingError.rateLimited(let interval),
             OfficialUsageError.rateLimited(let interval):
            status = .cooldown
            retryAt = interval.flatMap { $0.isFinite && $0 >= 0 ? now.addingTimeInterval($0) : nil }
        case CursorUsageError.cooldownActive, GrokBillingError.cooldownActive, OfficialUsageError.cooldownActive,
             GeminiUsageError.httpStatus(429), GeminiUsageError.tokenRefreshFailed(429):
            status = .cooldown
        case CursorUsageError.httpStatus(401), AntigravityQuotaError.httpStatus(401):
            status = .expiredCredentials
        default: break
        }
    }

    func account(provider: ProviderID, windows: [QuotaWindow], today: TokenUsage) -> ProviderAccountUsage {
        ProviderAccountUsage(
            id: provider.rawValue, label: "default", quotaWindows: windows, todayUsage: today,
            quotaStatus: status, quotaRetryAt: retryAt
        )
    }
}
