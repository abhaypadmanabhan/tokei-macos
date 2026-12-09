import XCTest
@testable import AIUsageDashboardCore

extension CursorProviderTests {
    func testFlagOnWithOnlyDesktopSessionExplainsCLIEnvironmentRequirement() async throws {
        let stateDB = tempDirectory.appendingPathComponent("state.vscdb")
        try createStateDatabase(at: stateDB, rows: [
            "cursorAuth/stripeMembershipType": CursorFixtures.proMembership,
            "cursorAuth/accessToken": CursorFixtures.jwt(sub: "1234567890") // no normalizable id
        ])
        let provider = CursorProvider(stateDatabaseURL: stateDB,
                                      limitsClient: .init(environment: { [:] }), userDefaults: userDefaults)
        userDefaults.set(true, forKey: "cursorNetworkUsageEnabled")
        let snapshot = try await provider.fetchSnapshot()
        XCTAssertTrue(snapshot.quotaWindows.isEmpty)
        XCTAssertEqual(snapshot.warnings.filter { $0.level == .warning }.map(\.message), [
            "Open Cursor and sign in to see usage. CLI plan limits need CURSOR_API_KEY in Tokei’s environment."
        ])
    }

    func testCLIPlanLimitsOverrideOnlineQuotaWithoutLosingTokensOrCost() async throws {
        let snapshot = try await mergedSnapshot(environment: ["CURSOR_API_KEY": "test-key"])
        XCTAssertEqual(snapshot.quotaWindows.map(\.label), ["Auto", "API", "Total"])
        XCTAssertEqual(snapshot.quotaWindows.map(\.used), [12.5, 43, 100])
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .eligible)
        XCTAssertEqual(snapshot.todayUsage.totalTokens, 1500)
        XCTAssertEqual(snapshot.costUsage?.amount ?? 0, 1234.62, accuracy: 0.01)
        XCTAssertTrue(snapshot.warnings.filter { $0.level == .warning }.isEmpty)
    }

    func testCLIFailuresPreserveSuccessfulOnlineQuotaAndAddNoWarning() async throws {
        for environment in [[:], ["CURSOR_AUTH_TOKEN": "unsupported"], ["CURSOR_AUTH_TOKEN": "unavailable"]] {
            let snapshot = try await mergedSnapshot(environment: environment)
            XCTAssertEqual(snapshot.quotaWindows.map(\.used), [40, 45])
            XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .eligible)
            XCTAssertEqual(snapshot.todayUsage.totalTokens, 1500)
            XCTAssertTrue(snapshot.warnings.filter { $0.level == .warning }.isEmpty)
        }
    }

    func testCLIFailurePreservesOnlineSuccessEvenWithoutSummary() async throws {
        let snapshot = try await mergedSnapshot(environment: [:], summary: .failure(CursorUsageError.httpStatus(500)))
        XCTAssertTrue(snapshot.quotaWindows.isEmpty)
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .eligible)
        XCTAssertEqual(snapshot.todayUsage.totalTokens, 1500)
        XCTAssertTrue(snapshot.warnings.filter { $0.level == .warning }.isEmpty)
    }

    func testMissingCLIAuthPreservesOnlineFailureAndQuotaState() async throws {
        let snapshot = try await mergedSnapshot(environment: [:], csv: .failure(CursorUsageError.httpStatus(500)))
        let warnings = snapshot.warnings.filter { $0.level == .warning }
        XCTAssertEqual(warnings.count, 1)
        XCTAssertEqual(warnings.first?.message,
                       "Could not read Cursor online usage. Falling back to offline data.")
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .requestFailed)
        XCTAssertTrue(snapshot.quotaWindows.isEmpty)
    }

    func testMissingSessionAndCLIAuthShowOneSignInWarning() async throws {
        let stateDB = tempDirectory.appendingPathComponent("state.vscdb")
        try createStateDatabase(at: stateDB, rows: [:])
        userDefaults.set(true, forKey: "cursorNetworkUsageEnabled")

        let snapshot = try await makeProvider(stateDB: stateDB).fetchSnapshot()

        XCTAssertEqual(snapshot.warnings.filter { $0.level == .warning }.map(\.message), [
            "Open Cursor and sign in to see usage. CLI plan limits need CURSOR_API_KEY in Tokei’s environment."
        ])
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .expiredCredentials)
        XCTAssertTrue(snapshot.quotaWindows.isEmpty)
    }

    func testMissingCLIAuthPreservesCorruptDatabaseWarning() async throws {
        let stateDB = tempDirectory.appendingPathComponent("corrupt.vscdb")
        try Data("synthetic corrupt SQLite fixture".utf8).write(to: stateDB)
        userDefaults.set(true, forKey: "cursorNetworkUsageEnabled")

        let snapshot = try await makeProvider(stateDB: stateDB).fetchSnapshot()

        XCTAssertTrue(snapshot.warnings.contains {
            $0.level == .warning && $0.message.hasPrefix("Cursor local state database could not be read:")
        })
    }

    func testAvailableCLILimitsStillWorkWhenOnlineUsageFails() async throws {
        let snapshot = try await mergedSnapshot(environment: ["CURSOR_API_KEY": "test-key"],
                                                csv: .failure(CursorUsageError.httpStatus(500)))
        XCTAssertEqual(snapshot.quotaWindows.map(\.used), [12.5, 43, 100])
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .eligible)
        XCTAssertNil(snapshot.todayUsage.totalTokens)
        XCTAssertTrue(snapshot.warnings.filter { $0.level == .warning }.isEmpty)
    }

    private func mergedSnapshot(
        environment: [String: String],
        csv: Result<String, Error> = .success(CursorFixtures.usageEventsCSV),
        summary: Result<Data, Error> = .success(Data(CursorFixtures.usageSummary.utf8))
    ) async throws -> ProviderSnapshot {
        let stateDB = tempDirectory.appendingPathComponent(UUID().uuidString + ".vscdb")
        try createStateDatabase(at: stateDB, rows: offlineRows(tabAccepted: 0, composerAccepted: 0))
        userDefaults.set(true, forKey: "cursorNetworkUsageEnabled")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CursorLimitsFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = referenceNow
        let provider = CursorProvider(
            stateDatabaseURL: stateDB, usageClient: MockCursorUsageClient(csv: csv, summary: summary),
            limitsClient: CursorCLILimitsClient(session: session, environment: { environment }),
            calendar: calendar, now: { now }, userDefaults: userDefaults
        )
        return try await provider.fetchSnapshot()
    }
}
