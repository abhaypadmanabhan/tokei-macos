import XCTest
@testable import AIUsageDashboardCore

extension CursorProviderTests {
    func testOnlyOverallUsagePublishesOneWindowWithExistingPlanLabel() async throws {
        let stateDB = tempDirectory.appendingPathComponent("state.vscdb")
        try createStateDatabase(at: stateDB, rows: offlineRows(tabAccepted: 0, composerAccepted: 0))
        userDefaults.set(true, forKey: "cursorNetworkUsageEnabled")
        let summary = """
        {"membershipType":"pro","billingCycleEnd":"2026-07-31T00:00:00.000Z",
         "individualUsage":{"plan":{"totalPercentUsed":42.5}}}
        """
        let client = MockCursorUsageClient(
            csv: .success(CursorFixtures.usageEventsCSV), summary: .success(Data(summary.utf8))
        )
        let snapshot = try await makeProvider(stateDB: stateDB, client: client).fetchSnapshot()

        XCTAssertEqual(snapshot.quotaWindows.count, 1)
        let quota = try XCTUnwrap(snapshot.quotaWindows.first)
        XCTAssertEqual(quota.used, 42.5)
        XCTAssertEqual(quota.remaining, 57.5)
        XCTAssertEqual(quota.label, "Pro (active)")
        XCTAssertNil(quota.bucketKey)
        XCTAssertEqual(quota.observedAt, referenceNow)
    }
}

extension CursorProviderTests {
    private func billingSnapshot(
        membership: String, flag: String = "true", grokOptIn: Bool = true
    ) async throws -> ProviderSnapshot {
        let stateDB = tempDirectory.appendingPathComponent(UUID().uuidString + ".vscdb")
        var rows = offlineRows(tabAccepted: 0, composerAccepted: 0)
        rows["cursorAuth/stripeMembershipType"] = membership
        try createStateDatabase(at: stateDB, rows: rows)
        userDefaults.set(true, forKey: "cursorNetworkUsageEnabled")
        userDefaults.set(grokOptIn, forKey: GrokProvider.networkUsageEnabledKey)
        defer { userDefaults.removeObject(forKey: GrokProvider.networkUsageEnabledKey) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = referenceNow
        return try await CursorProvider(
            stateDatabaseURL: stateDB,
            usageClient: MockCursorUsageClient(csv: .success(CursorFixtures.usageEventsCSV),
                                               summary: .success(Data(CursorFixtures.usageSummary
                                                .replacingOccurrences(of: "\"pro\"", with: "\"\(membership)\"").utf8))),
            limitsClient: .init(environment: { [:] }), grokBillingClient: QuotaBillingStub(flag: flag),
            calendar: calendar, now: { now }, userDefaults: userDefaults
        ).fetchSnapshot()
    }

    func testCursorProKeepsSeparateQuotaWithUnifiedGrokLogin() async throws {
        let snapshot = try await billingSnapshot(membership: "pro")
        XCTAssertEqual(snapshot.quotaWindows.map(\.bucketKey), ["cursor_auto", "cursor_api"])
    }

    func testUnifiedQuotaPreservesCursorTokenHistoryAndCost() async throws {
        let before = try await billingSnapshot(membership: "super", grokOptIn: false)
        let after = try await billingSnapshot(membership: "super")
        XCTAssertEqual(before.todayUsage.totalTokens, 1500)
        XCTAssertEqual(after.quotaWindows.map(\.bucketKey), ["supergrok_pool"])
        XCTAssertEqual(after.todayUsage.totalTokens, before.todayUsage.totalTokens)
        XCTAssertEqual(after.weekUsage.totalTokens, before.weekUsage.totalTokens)
        XCTAssertEqual(after.monthUsage?.totalTokens, before.monthUsage?.totalTokens)
        XCTAssertEqual(after.costUsage?.amount, before.costUsage?.amount)
        XCTAssertEqual(after.dailyTotals, before.dailyTotals)
        XCTAssertEqual(after.hourlyTotals, before.hourlyTotals)
        XCTAssertEqual(after.dailyCacheReadTotals, before.dailyCacheReadTotals)
    }

    func testBillingFailureNeverExposesAccountErrorText() async throws {
        let snapshot = try await billingSnapshot(membership: "super", flag: "leak")
        XCTAssertFalse(snapshot.warnings.contains { $0.message.contains("SECRET") })
        XCTAssertTrue(snapshot.warnings.contains {
            $0.message == "Grok billing unavailable. Usage source: legacy Cursor fallback."
        })
        XCTAssertEqual(snapshot.quotaWindows.map(\.bucketKey), ["cursor_auto", "cursor_api"])
    }
}

private struct QuotaBillingStub: GrokBillingClient {
    let flag: String
    func fetchBilling() async throws -> Data {
        if flag == "leak" {
            throw NSError(domain: "SECRET-token", code: 1, userInfo: [NSLocalizedDescriptionKey: "SECRET"])
        }
        return Data("{\"config\":{\"isUnifiedBillingUser\":\(flag),\"creditUsagePercent\":37}}".utf8)
    }
}
