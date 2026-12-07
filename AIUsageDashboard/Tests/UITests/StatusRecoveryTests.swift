import XCTest
@testable import AIUsageDashboardCore

final class StatusRecoveryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testGeminiDeadlineAndOtherRetryAfterValuesArePreserved() {
        let until = now.addingTimeInterval(120)
        let gemini = QuotaFetchState(error: GeminiUsageError.cooldownActive(until: until), now: now)
        XCTAssertEqual(gemini.status, .cooldown)
        XCTAssertEqual(gemini.retryAt, until)
        let cursor = QuotaFetchState(error: CursorUsageError.rateLimited(retryAfter: 120), now: now)
        XCTAssertEqual(cursor.status, .cooldown)
        XCTAssertEqual(cursor.retryAt, until)
        let github = QuotaFetchState(error: OfficialUsageError.rateLimited(retryAfter: 120), now: now)
        XCTAssertEqual(github.retryAt, until)
        let grok = QuotaFetchState(error: GrokBillingError.cooldownActive, now: now)
        XCTAssertEqual(grok.status, .cooldown)
        XCTAssertNil(grok.retryAt, "No deadline is invented when the client supplies none")
    }

    func testRecoveryRequiresTheAccountBeingRepaired() {
        func snapshot(_ repaired: AccountQuotaStatus) -> ProviderSnapshot {
            ProviderSnapshot(
                providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
                todayUsage: .unavailable, weekUsage: .unavailable,
                accounts: [
                    ProviderAccountUsage(id: "healthy", label: "other", quotaWindows: [],
                                         todayUsage: .unavailable, quotaStatus: .eligible),
                    ProviderAccountUsage(id: "repair", label: "profile", quotaWindows: [],
                                         todayUsage: .unavailable, quotaStatus: repaired)
                ]
            )
        }
        let failed = SignInSteps.focusedLine(
            for: .claudeCode, name: "Claude Code", snapshot: snapshot(.requestFailed), accountID: "repair"
        )
        XCTAssertEqual(failed?.needsRetry, true)
        let recovered = SignInSteps.focusedLine(
            for: .claudeCode, name: "Claude Code", snapshot: snapshot(.eligible), accountID: "repair"
        )
        XCTAssertEqual(recovered?.needsRetry, false)
    }
}

extension StatusRecoveryTests {
    func testTypedFailureKeepsCachedValuesAndOriginalAge() throws {
        let date = Calendar.current.startOfDay(for: now).addingTimeInterval(12 * 3_600)
        let earlier = date.addingTimeInterval(-60)
        let window = QuotaWindow(providerID: .gemini, type: .daily, used: 50, limit: 100,
                                 confidence: .providerReported, source: "fixture", observedAt: earlier)
        let previous = ProviderSnapshot(
            providerID: .gemini, displayName: "Gemini", authStatus: .authenticated,
            quotaWindows: [window], todayUsage: TokenUsage(inputTokens: 123, confidence: .exact),
            weekUsage: .unavailable, lastSyncedAt: earlier,
            accounts: [ProviderAccountUsage(id: "gemini", label: "default", quotaWindows: [window],
                                          todayUsage: .unavailable, quotaStatus: .eligible)]
        )
        let failure = ProviderSnapshot(
            providerID: .gemini, displayName: "Gemini", authStatus: .authenticated,
            todayUsage: .unavailable, weekUsage: .unavailable, lastSyncedAt: date,
            accounts: [ProviderAccountUsage(id: "gemini", label: "default", quotaWindows: [],
                                          todayUsage: .unavailable, quotaStatus: .cooldown,
                                          quotaRetryAt: date.addingTimeInterval(120))]
        )
        let carried = try XCTUnwrap(SyncErrorCarryForward.merge(
            refreshed: [failure], previous: [previous], now: date
        ).first)
        XCTAssertEqual(carried.todayUsage.totalTokens, 123)
        XCTAssertEqual(carried.quotaWindows.first?.used, 50)
        XCTAssertEqual(carried.quotaWindows.first?.confidence, .estimated)
        XCTAssertEqual(carried.lastSyncedAt, earlier)
        XCTAssertEqual(carried.quotaWindows.first?.observedAt, earlier)
        XCTAssertEqual(carried.accounts?.first?.quotaStatus, .cooldown)
        XCTAssertEqual(carried.accounts?.first?.quotaRetryAt, date.addingTimeInterval(120))
    }
}
