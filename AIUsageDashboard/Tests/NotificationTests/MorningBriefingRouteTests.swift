import XCTest
@testable import AIUsageDashboardCore

final class MorningBriefingRouteTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        value.locale = Locale(identifier: "en_US_POSIX")
        return value
    }
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 8))! }

    private func window(_ provider: ProviderID, _ type: QuotaWindowType, used: Double,
                        resetIn: TimeInterval? = 86_400) -> QuotaWindow {
        QuotaWindow(providerID: provider, type: type, used: used, limit: 100,
                    resetAt: resetIn.map { now.addingTimeInterval($0) }, confidence: .providerReported,
                    source: "fixture", observedAt: now)
    }

    private func snapshot(_ provider: ProviderID, _ windows: [QuotaWindow],
                          accounts: [ProviderAccountUsage]? = nil) -> ProviderSnapshot {
        ProviderSnapshot(providerID: provider, displayName: provider == .codex ? "Codex" : "Claude Code",
                         authStatus: .authenticated, quotaWindows: windows,
                         todayUsage: .unavailable, weekUsage: .unavailable, accounts: accounts)
    }

    private func briefing(_ snapshots: [ProviderSnapshot]) throws -> MorningBriefing {
        try XCTUnwrap(MorningBriefing.make(snapshots: snapshots, now: now, calendar: calendar))
    }

    func testSamePlanKeepsExistingWording() throws {
        let value = try briefing([snapshot(.claudeCode, [window(.claudeCode, .weekly, used: 40)])])
        XCTAssertEqual(value.body, "Claude Code weekly: 60% unused, resets Tue 08:00. " +
                       "Route today's work to Claude Code.")
    }

    func testNearlyFullFiveHourWindowExplainsDifferentProvider() throws {
        let input = [snapshot(.claudeCode, [window(.claudeCode, .weekly, used: 40),
                                            window(.claudeCode, .fiveHour, used: 95, resetIn: 7200)]),
                     snapshot(.codex, [window(.codex, .weekly, used: 50)])]
        let value = try briefing(input)
        XCTAssertEqual(value.window.providerID, .claudeCode)
        XCTAssertEqual(RoutePlan.make(snapshots: input, now: now).recommendation?.providerID, .codex)
        XCTAssertEqual(value.body, "Claude Code weekly: 60% unused, resets Tue 08:00. " +
                       "Its 5-hour window is nearly full until Mon 10:00, so start with Codex. " +
                       "Also going to waste: Codex (50%).")
    }

    func testSameProviderDifferentAccountUsesWastedAccountsWindow() throws {
        let busy = [window(.claudeCode, .weekly, used: 40),
                    window(.claudeCode, .fiveHour, used: 95, resetIn: 7200)]
        let ready = [window(.claudeCode, .weekly, used: 50)]
        // Duplicate labels must not make the two identities look like the same account.
        let accounts = [ProviderAccountUsage(id: "busy", accountID: "busy", label: "work",
                                            quotaWindows: busy, todayUsage: .unavailable, quotaStatus: .eligible),
                        ProviderAccountUsage(id: "ready", accountID: "ready", label: "work",
                                            quotaWindows: ready, todayUsage: .unavailable, quotaStatus: .eligible)]
        let value = try briefing([snapshot(.claudeCode, busy, accounts: accounts)])
        XCTAssertEqual(value.window.accountID, "busy")
        XCTAssertEqual(value.routeAdvice,
                       "Its 5-hour window is nearly full until Mon 10:00, so start with Claude Code (work).")
    }

    func testUnknownResetNamesWindowWithoutInventingTime() throws {
        let value = try briefing([
            snapshot(.claudeCode, [window(.claudeCode, .weekly, used: 40),
                                   window(.claudeCode, .fiveHour, used: 95, resetIn: nil)]),
            snapshot(.codex, [window(.codex, .weekly, used: 50)])
        ])
        XCTAssertEqual(value.routeAdvice, "Its 5-hour window is nearly full, so start with Codex.")
    }

    func testDifferentTargetForOtherReasonClaimsNoCause() throws {
        let value = try briefing([
            snapshot(.claudeCode, [window(.claudeCode, .weekly, used: 40),
                                   window(.claudeCode, .fiveHour, used: 80, resetIn: 7200)]),
            snapshot(.codex, [window(.codex, .weekly, used: 50)])
        ])
        XCTAssertEqual(value.routeAdvice, "Route today's work to Codex.")
    }

    func testNoRecommendationKeepsFreshCapacityAdvice() throws {
        let value = try briefing([snapshot(.claudeCode, [window(.claudeCode, .weekly, used: 40),
                                                        window(.claudeCode, .fiveHour, used: 95, resetIn: 7200)])])
        XCTAssertEqual(value.routeAdvice, "Check Route for fresh capacity before sending work.")
    }
}
