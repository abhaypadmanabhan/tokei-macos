import XCTest
@testable import AIUsageDashboardCore

extension CursorProviderTests {
    private func failurePoolSnapshot(
        membership: String? = "super", server: String? = "super",
        csv: Result<String, Error> = .success(CursorFixtures.usageEventsCSV),
        grok: Bool = true, encrypted: Bool = false, missing: Bool = false, cli: Bool = false
    ) async throws -> ProviderSnapshot {
        let stateDB = tempDirectory.appendingPathComponent(UUID().uuidString + ".vscdb")
        var rows = offlineRows(tabAccepted: 0, composerAccepted: 0)
        rows["cursorAuth/stripeMembershipType"] = membership
        if encrypted { rows["cursorAuth/accessToken"] = Self.encryptedToken }
        if missing { rows.removeValue(forKey: "cursorAuth/accessToken") }
        try createStateDatabase(at: stateDB, rows: rows)
        userDefaults.set(true, forKey: "cursorNetworkUsageEnabled")
        userDefaults.set(grok, forKey: GrokProvider.networkUsageEnabledKey)
        defer { userDefaults.removeObject(forKey: GrokProvider.networkUsageEnabledKey) }
        let summary = server.map {
            Data(CursorFixtures.usageSummary.replacingOccurrences(of: "\"pro\"", with: "\"\($0)\"").utf8)
        }
        let billing = FailurePoolBilling(
            allowed: server == nil || server == "  " || server == "super" || encrypted || missing
        )
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CursorLimitsFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = referenceNow
        return try await CursorProvider(
            stateDatabaseURL: stateDB,
            usageClient: MockCursorUsageClient(csv: csv, summary: summary.map { .success($0) }
                ?? .failure(CursorUsageError.httpStatus(503))),
            limitsClient: .init(session: session, environment: { cli ? ["CURSOR_API_KEY": "test-key"] : [:] }),
            grokBillingClient: billing, calendar: calendar, now: { now }, userDefaults: userDefaults
        ).fetchSnapshot()
    }

    private func assertHistorySurvives(grok: Bool, cli: Bool = false) async throws {
        let good = try await failurePoolSnapshot(grok: grok)
        XCTAssertEqual(good.todayUsage.totalTokens, 1500)
        let cases: [(CursorUsageError, AccountQuotaStatus)] = [
            (.httpStatus(503), .requestFailed), (.httpStatus(401), .expiredCredentials),
            (.rateLimited(retryAfter: 60), .cooldown)
        ]
        for (error, status) in cases {
            let failed = try await failurePoolSnapshot(csv: .failure(error), grok: grok, cli: cli)
            let after = try XCTUnwrap(SyncErrorCarryForward.merge(
                refreshed: [failed], previous: [good], now: Date()
            ).first)
            XCTAssertEqual(after.accounts?.first?.quotaStatus, status)
            XCTAssertEqual(after.weekUsage.totalTokens, good.weekUsage.totalTokens)
            XCTAssertEqual(after.costUsage?.amount, good.costUsage?.amount)
            XCTAssertEqual(after.dailyTotals, good.dailyTotals)
            if status == .cooldown {
                XCTAssertEqual(after.accounts?.first?.quotaRetryAt, referenceNow.addingTimeInterval(60))
            }
            let line = ProviderStatusLine.line(for: after, now: referenceNow)?.text
            switch status {
            case .expiredCredentials: XCTAssertEqual(line, "Sign in again")
            case .requestFailed: XCTAssertEqual(line, "Couldn't reach Grok Build")
            case .cooldown: XCTAssertTrue(line?.hasPrefix("Paused until ") == true)
            default: XCTFail("Unexpected status")
            }
            if grok {
                XCTAssertNil(ConfidenceSource.quotaCaption(
                    .providerReported, provider: "Grok Build", observedAt: referenceNow,
                    now: referenceNow, refreshWindow: 300
                ))
                XCTAssertEqual(after.quotaWindows.first?.used, 37)
                XCTAssertEqual(after.quotaWindows.first?.confidence, .providerReported)
                XCTAssertEqual(after.quotaWindows.first?.observedAt, referenceNow)
                XCTAssertEqual(after.quotaWindows.first?.source, "cli-chat-proxy.grok.com/v1/billing")
            }
        }
    }

    func testProbe451AControlHistorySurvivesCursorFailure() async throws {
        try await assertHistorySurvives(grok: false)
    }

    func testProbe451AUnifiedHistorySurvivesCursorFailure() async throws {
        try await assertHistorySurvives(grok: true)
    }

    func testUnifiedFailureSurvivesReadableCLILimits() async throws {
        try await assertHistorySurvives(grok: true, cli: true)
    }

    func testProbe451BControlServerProWithoutLocalMembership() async throws {
        let snapshot = try await failurePoolSnapshot(membership: nil, server: "pro", grok: false)
        XCTAssertEqual(snapshot.quotaWindows.map(\.bucketKey), ["cursor_auto", "cursor_api"])
    }

    func testProbe451BServerProWithoutLocalMembership() async throws {
        let snapshot = try await failurePoolSnapshot(membership: nil, server: "pro")
        XCTAssertEqual(snapshot.quotaWindows.map(\.bucketKey), ["cursor_auto", "cursor_api"])
        XCTAssertFalse(snapshot.warnings.contains { $0.message.contains("Usage source:") })
    }

    func testProbe451BServerProWithStaleLocalSuper() async throws {
        let snapshot = try await failurePoolSnapshot(server: "pro")
        XCTAssertEqual(snapshot.quotaWindows.map(\.bucketKey), ["cursor_auto", "cursor_api"])
    }

    func testServerSuperOverridesSavedPro() async throws {
        let snapshot = try await failurePoolSnapshot(membership: "pro")
        XCTAssertEqual(snapshot.quotaWindows.map(\.bucketKey), ["supergrok_pool"])
        XCTAssertEqual(snapshot.quotaWindows.first?.used, 37)
        XCTAssertEqual(snapshot.quotaWindows.first?.source, "cli-chat-proxy.grok.com/v1/billing")
    }

    func testSummaryProSurvivesCSVFailureAndCarriesCursorWindows() async throws {
        let good = try await failurePoolSnapshot(membership: "pro", server: "pro")
        let failed = try await failurePoolSnapshot(server: "pro", csv: .failure(CursorUsageError.httpStatus(503)))
        XCTAssertTrue(failed.quotaWindows.isEmpty)
        XCTAssertFalse(failed.warnings.contains { $0.message.contains("Usage source:") })
        let merged = try XCTUnwrap(SyncErrorCarryForward.merge(
            refreshed: [failed], previous: [good], now: referenceNow
        ).first)
        XCTAssertEqual(merged.quotaWindows.map(\.bucketKey), ["cursor_auto", "cursor_api"])
    }

    func testEncryptedPoolOmitsOptInAdviceOnlyWhenPoolVisible() async throws {
        for grok in [true, false] {
            let snapshot = try await failurePoolSnapshot(grok: grok, encrypted: true)
            XCTAssertEqual(snapshot.quotaWindows.isEmpty, !grok)
            XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, grok ? .eligible : .disabled)
            XCTAssertEqual(snapshot.warnings.contains { $0.message.contains("turn on Grok usage to see it") }, !grok)
            XCTAssertTrue(snapshot.warnings.contains { $0.message.hasPrefix(CursorProvider.encryptedSignInWarning) })
            XCTAssertTrue(snapshot.warnings.contains { $0.message == SharedQuotaPool.superGrokNotice })
        }
    }

    func testMissingOrBlankServerMembershipUsesSavedPlan() async throws {
        for server: String? in [nil, "  "] {
            let snapshot = try await failurePoolSnapshot(server: server)
            XCTAssertEqual(snapshot.quotaWindows.map(\.bucketKey), ["supergrok_pool"])
        }
    }

    func testMissingSessionKeepsExpiredStatusWithLivePool() async throws {
        let snapshot = try await failurePoolSnapshot(missing: true)
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .expiredCredentials)
        XCTAssertEqual(snapshot.quotaWindows.first?.used, 37)
    }
}

private struct FailurePoolBilling: GrokBillingClient {
    let allowed: Bool
    func fetchBilling() async throws -> Data {
        XCTAssertTrue(allowed, "Server non-Super membership must never call Grok billing")
        return Data("{\"config\":{\"isUnifiedBillingUser\":true,\"creditUsagePercent\":37}}".utf8)
    }
}
