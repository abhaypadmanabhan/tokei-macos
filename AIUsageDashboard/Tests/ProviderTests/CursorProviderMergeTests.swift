import XCTest
@testable import AIUsageDashboardCore

extension CursorProviderTests {
    private enum OnlineCase: CaseIterable {
        case success, encrypted, missing, failure

        var warning: String? {
            switch self {
            case .success: return nil
            case .encrypted:
                return "Grok Build keeps its sign-in encrypted in the macOS keychain, so Tokei "
                    + "can't read Grok Build usage online."
            case .missing: return "Open Grok Build and sign in to see usage."
            case .failure: return "Could not read Grok Build online usage. Falling back to offline data."
            }
        }

        var status: AccountQuotaStatus {
            switch self {
            case .success: return .eligible
            case .encrypted: return .disabled
            case .missing: return .expiredCredentials
            case .failure: return .requestFailed
            }
        }
    }

    private enum CLICase: CaseIterable {
        case available, noCredentials, rejected, unsupported, unavailable

        var environment: [String: String] {
            switch self {
            case .available: return ["CURSOR_API_KEY": "test-key"]
            case .noCredentials: return [:]
            case .rejected: return ["CURSOR_AUTH_TOKEN": "rejected"]
            case .unsupported: return ["CURSOR_AUTH_TOKEN": "unsupported"]
            case .unavailable: return ["CURSOR_AUTH_TOKEN": "unavailable"]
            }
        }

        var warning: String? {
            switch self {
            case .available, .noCredentials: return nil
            case .rejected: return "Grok Build CLI credentials were rejected. Sign in to the Grok Build CLI again."
            case .unsupported: return "This Grok Build account does not report plan limits."
            case .unavailable: return "Grok Build could not read plan limits."
            }
        }

        var status: AccountQuotaStatus {
            switch self {
            case .available: return .eligible
            case .noCredentials: return .disabled
            case .rejected: return .expiredCredentials
            case .unsupported: return .noQuotaSource
            case .unavailable: return .requestFailed
            }
        }
    }

    func testNetworkOffReusesTokenFreeParseForAuthenticationAndSnapshot() async throws {
        let stateDB = tempDirectory.appendingPathComponent("state.vscdb")
        try createStateDatabase(at: stateDB, rows: offlineRows(tabAccepted: 0, composerAccepted: 0))
        let fileManager = CountingFileManager()
        let parser = CursorStateDBParser(fileManager: fileManager, calendar: Calendar(identifier: .gregorian))
        let offline = await parser.parse(stateDatabaseURL: stateDB, includeAccessToken: false)
        XCTAssertNil(offline.accessToken)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UnexpectedCursorRequestProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let provider = CursorProvider(
            stateDatabaseURL: stateDB, parser: parser, usageClient: UnexpectedCursorUsageClient(),
            limitsClient: .init(session: session, environment: { ["CURSOR_API_KEY": "test-key"] }),
            userDefaults: userDefaults
        )

        let auth = try await provider.authenticate()
        let snapshot = try await provider.fetchSnapshot()

        XCTAssertEqual(auth, .authenticated)
        XCTAssertEqual(snapshot.authStatus, .authenticated)
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .disabled)
        XCTAssertEqual(snapshot.warnings.map(\.message), offline.warnings.map(\.message))
        // A token-reading parse has a different cache key and would make a second copy.
        XCTAssertEqual(fileManager.cursorSnapshotDirectories.count, 1,
                       "Both entry points must reuse the token-free parse while network usage is off")
    }

    func testFailedSyncWithCLILimitsPreservesHistory() async throws {
        let good = try await mergedSnapshot(online: .success, cli: .available)
        let failed = try await mergedSnapshot(online: .failure, cli: .available,
                                              csv: .failure(CursorUsageError.httpStatus(503)))
        let after = try XCTUnwrap(SyncErrorCarryForward.merge(
            refreshed: [failed], previous: [good], now: referenceNow
        ).first)
        XCTAssertEqual(after.accounts?.first?.quotaStatus, .requestFailed)
        XCTAssertEqual(after.weekUsage.totalTokens, good.weekUsage.totalTokens)
        XCTAssertNotNil(good.weekUsage.totalTokens)
        XCTAssertEqual(after.costUsage?.amount, good.costUsage?.amount)
        XCTAssertEqual(after.dailyTotals, good.dailyTotals)
        XCTAssertEqual(after.quotaWindows.map(\.used), [12.5, 43, 100])
    }

    func testCLIOnlyAccountStaysEligibleWhenNoUnifiedPoolWasRead() async throws {
        userDefaults.set(true, forKey: GrokProvider.networkUsageEnabledKey)
        defer { userDefaults.removeObject(forKey: GrokProvider.networkUsageEnabledKey) }
        let snapshot = try await mergedSnapshot(online: .missing, cli: .available, membership: "")
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .eligible)
        XCTAssertEqual(snapshot.quotaWindows.map(\.used), [12.5, 43, 100])
    }

    func testOnlineAndCLIResultsMergeAdditively() async throws {
        for online in OnlineCase.allCases {
            for cli in CLICase.allCases {
                let context = "online=\(online), CLI=\(cli)"
                let snapshot = try await mergedSnapshot(online: online, cli: cli)
                let usesCLI = online != .success && cli == .available
                let expectedStatus = online == .failure ? online.status
                    : usesCLI || online == .encrypted ? cli.status : online.status
                XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, expectedStatus, context)
                XCTAssertEqual(snapshot.authStatus,
                               online == .missing && !usesCLI ? .unauthenticated : .authenticated, context)
                XCTAssertEqual(snapshot.quotaWindows.map(\.bucketKey), online == .success
                               ? ["cursor_auto", "cursor_api"]
                               : usesCLI ? ["autoPercentUsed", "apiPercentUsed", "totalPercentUsed"] : [], context)
                XCTAssertEqual(snapshot.quotaWindows.map(\.used), online == .success
                               ? [40, 45] : usesCLI ? [12.5, 43, 100] : [], context)
                let expectedWarnings = ["Plan: Pro (active)"] + [online.warning, cli.warning].compactMap { $0 }
                XCTAssertEqual(snapshot.warnings.map(\.message), expectedWarnings, context)
                XCTAssertEqual(snapshot.warnings.filter { $0.level == .warning }.count,
                               expectedWarnings.count - 1, context)
                XCTAssertEqual(snapshot.todayUsage.totalTokens, online == .success ? 1500 : nil, context)
                XCTAssertEqual(snapshot.costUsage?.amount, online == .success ? 1234.62 : nil, context)
                if online == .encrypted && cli == .noCredentials {
                    XCTAssertNotEqual(snapshot.accounts?.first?.quotaStatus, .expiredCredentials)
                    XCTAssertFalse(snapshot.warnings.contains {
                        $0.message.localizedCaseInsensitiveContains("sign in")
                    })
                }
            }
        }
    }

    func testEncryptedSuperUsesGrokPoolWithoutAddingASecondWindow() async throws {
        let cursor = try await mergedSnapshot(online: .encrypted, cli: .noCredentials, membership: "super")
        XCTAssertTrue(cursor.warnings.contains {
            $0.level == .info && $0.message == "Quota: Grok family pool, shared with Grok; counted once there."
        })
        XCTAssertTrue(cursor.quotaWindows.isEmpty)
        XCTAssertEqual(cursor.accounts?.first?.quotaStatus, .disabled)
        let now = referenceNow
        let grok = ProviderSnapshot(
            providerID: .grok, displayName: "Grok", authStatus: .authenticated,
            quotaWindows: [QuotaWindow(
                providerID: .grok, type: .weekly, used: 33, limit: 100,
                resetAt: now.addingTimeInterval(86_400), confidence: .providerReported, source: "fixture",
                label: "Grok family pool", bucketKey: "supergrok_pool", observedAt: now
            )], todayUsage: .unavailable, weekUsage: .unavailable
        )
        let snapshots = SharedQuotaPool.deduplicated([cursor, grok], now: now)
        let reading = SharedQuotaPool.alternateSuperGrokReading(for: cursor, in: snapshots, now: now)
        XCTAssertEqual(reading?.used, 33)
        XCTAssertEqual(reading?.providerID, .grok)
        XCTAssertEqual(snapshots.flatMap(\.quotaWindows).count, 1)
        XCTAssertEqual(UtilizationEngine.aggregate(from: snapshots)?.coveredProviders, [.grok])
        XCTAssertEqual(UtilizationEngine.aggregate(from: snapshots)?.usedPercent, 33)
        XCTAssertEqual(UtilizationEngine.utilizations(from: snapshots).map(\.providerID), [.grok])
        XCTAssertEqual(cursor.todayUsage.totalTokens, nil)
    }

    func testEncryptedNonSuperDoesNotBorrowGrokPool() async throws {
        let cursor = try await mergedSnapshot(online: .encrypted, cli: .noCredentials)
        XCTAssertFalse(cursor.warnings.contains { $0.message.contains("SuperGrok") })
        XCTAssertTrue(cursor.quotaWindows.isEmpty)
        XCTAssertEqual(cursor.accounts?.first?.quotaStatus, .disabled)
    }

    func testCLIAvailableKeepsOnlineSuperGrokPoolAndUsage() async throws {
        let summary = CursorFixtures.usageSummary.replacingOccurrences(of: "\"pro\"", with: "\"super\"")
        let snapshot = try await mergedSnapshot(online: .success, cli: .available, membership: "super",
                                                summary: .success(Data(summary.utf8)))
        XCTAssertEqual(snapshot.quotaWindows.map(\.bucketKey), [SharedQuotaPool.superGrokBucketKey])
        XCTAssertEqual(snapshot.quotaWindows.map(\.label), [SharedQuotaPool.superGrokLabel])
        XCTAssertEqual(snapshot.quotaWindows.map(\.used), [42.5])
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .eligible)
        XCTAssertEqual(snapshot.authStatus, .authenticated)
        XCTAssertEqual(snapshot.todayUsage.totalTokens, 1500)
        XCTAssertEqual(snapshot.costUsage?.amount, 1234.62)
        XCTAssertEqual(snapshot.warnings.map(\.message), ["Plan: Super (active)"])
    }

    func testCLIAvailableFillsMissingOnlineSummaryWithoutLosingUsage() async throws {
        let snapshot = try await mergedSnapshot(online: .success, cli: .available,
                                                summary: .failure(CursorUsageError.httpStatus(500)))
        XCTAssertEqual(snapshot.quotaWindows.map(\.used), [12.5, 43, 100])
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .eligible)
        XCTAssertEqual(snapshot.todayUsage.totalTokens, 1500)
        XCTAssertEqual(snapshot.costUsage?.amount, 1234.62)
        XCTAssertEqual(snapshot.warnings.map(\.message), ["Plan: Pro (active)"])
    }

    func testCLIUnavailablePreservesOnlineAuthAndCooldownStates() async throws {
        let cases: [(CursorUsageError, AccountQuotaStatus)] = [
            (.httpStatus(401), .expiredCredentials), (.rateLimited(retryAfter: 60), .cooldown)
        ]
        for (error, expected) in cases {
            let snapshot = try await mergedSnapshot(online: .failure, cli: .unavailable,
                                                    csv: .failure(error))
            XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, expected)
            XCTAssertEqual(snapshot.warnings.map(\.message), [
                "Plan: Pro (active)",
                "Could not read Grok Build online usage. Falling back to offline data.",
                "Grok Build could not read plan limits."
            ])
        }
    }

    func testMissingCLIAuthPreservesCorruptDatabaseWarning() async throws {
        let stateDB = tempDirectory.appendingPathComponent("corrupt.vscdb")
        try Data("synthetic corrupt SQLite fixture".utf8).write(to: stateDB)
        userDefaults.set(true, forKey: "cursorNetworkUsageEnabled")
        let snapshot = try await makeProvider(stateDB: stateDB).fetchSnapshot()
        XCTAssertTrue(snapshot.warnings.contains {
            $0.level == .warning && $0.message.hasPrefix("Grok Build local state database could not be read:")
        })
        XCTAssertEqual(snapshot.warnings.last?.message, "Open Grok Build and sign in to see usage.")
        XCTAssertEqual(snapshot.warnings.count, 2)
    }

    private func mergedSnapshot(
        online: OnlineCase,
        cli: CLICase,
        membership: String = "pro",
        csv: Result<String, Error>? = nil,
        summary: Result<Data, Error> = .success(Data(CursorFixtures.usageSummary.utf8))
    ) async throws -> ProviderSnapshot {
        let stateDB = tempDirectory.appendingPathComponent(UUID().uuidString + ".vscdb")
        var rows = offlineRows(tabAccepted: 0, composerAccepted: 0)
        rows["cursorAuth/stripeMembershipType"] = membership
        if online == .encrypted { rows["cursorAuth/accessToken"] = Self.encryptedToken }
        if online == .missing { rows.removeValue(forKey: "cursorAuth/accessToken") }
        try createStateDatabase(at: stateDB, rows: rows)
        userDefaults.set(true, forKey: "cursorNetworkUsageEnabled")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = cli == .noCredentials
            ? [UnexpectedCursorRequestProtocol.self] : [CursorLimitsFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = referenceNow
        let client: CursorUsageClient = online == .encrypted || online == .missing
            ? UnexpectedCursorUsageClient()
            : MockCursorUsageClient(csv: csv ?? (online == .failure
                ? .failure(CursorUsageError.httpStatus(500)) : .success(CursorFixtures.usageEventsCSV)),
                summary: summary)
        let provider = CursorProvider(
            stateDatabaseURL: stateDB, usageClient: client,
            limitsClient: CursorCLILimitsClient(session: session, environment: { cli.environment }),
            grokBillingClient: BuildBillingStub(flag: "failure"),
            calendar: calendar, now: { now }, userDefaults: userDefaults
        )
        return try await provider.fetchSnapshot()
    }
}

/// Offline fixtures must never silently acquire the production network client.
struct UnexpectedCursorUsageClient: CursorUsageClient {
    func fetchUsageEventsCSV(cookie: String) async throws -> String {
        XCTFail("Unexpected Grok Build online CSV request")
        throw CursorUsageError.unexpectedResponse
    }

    func fetchUsageSummary(cookie: String) async throws -> Data {
        XCTFail("Unexpected Grok Build online summary request")
        throw CursorUsageError.unexpectedResponse
    }
}

extension CursorProviderTests {
    func testUnifiedBillingSelectionAndLegacyFallback() async throws {
        userDefaults.set(true, forKey: "cursorNetworkUsageEnabled")
        userDefaults.set(true, forKey: GrokProvider.networkUsageEnabledKey)
        defer { userDefaults.removeObject(forKey: GrokProvider.networkUsageEnabledKey) }
        for flag in ["true", "false", "null", "failure"] {
            let provider = CursorProvider(
                stateDatabaseURL: tempDirectory.appendingPathComponent("missing.vscdb"),
                limitsClient: .init(environment: { [:] }),
                grokBillingClient: BuildBillingStub(flag: flag), userDefaults: userDefaults
            )
            let snapshot = try await provider.fetchSnapshot()
            if flag == "true" {
                XCTAssertEqual(snapshot.quotaWindows.first?.used, 37)
                XCTAssertEqual(snapshot.quotaWindows.first?.providerID, .cursor)
                XCTAssertEqual(snapshot.quotaWindows.first?.bucketKey, "supergrok_pool")
                XCTAssertEqual(snapshot.quotaWindows.first?.source, "cli-chat-proxy.grok.com/v1/billing")
                let grok = ProviderSnapshot(
                    providerID: .grok, displayName: "Grok", authStatus: .authenticated,
                    quotaWindows: snapshot.quotaWindows, todayUsage: .unavailable, weekUsage: .unavailable,
                    warnings: [], lastSyncedAt: Date()
                )
                let counted = SharedQuotaPool.deduplicated([snapshot, grok])
                XCTAssertEqual(counted.flatMap(\.quotaWindows).count, 1)
            } else {
                XCTAssertTrue(snapshot.quotaWindows.isEmpty, flag)
                let source = flag == "failure"
                    ? "Grok billing unavailable. Usage source: legacy Cursor fallback."
                    : "Usage source: legacy Cursor billing."
                XCTAssertTrue(snapshot.warnings.contains { $0.message == source }, flag)
                XCTAssertTrue(snapshot.warnings.contains { $0.message.contains("Open Grok Build") }, flag)
            }
        }
    }

    func testBuildBillingRequiresBothUsageOptIns() async throws {
        for (cursor, grok) in [(false, true), (true, false), (false, false)] {
            userDefaults.set(cursor, forKey: "cursorNetworkUsageEnabled")
            userDefaults.set(grok, forKey: GrokProvider.networkUsageEnabledKey)
            let client = BuildBillingCounter()
            let provider = CursorProvider(
                stateDatabaseURL: tempDirectory.appendingPathComponent("missing.vscdb"),
                limitsClient: .init(environment: { [:] }), grokBillingClient: client,
                userDefaults: userDefaults
            )
            _ = try await provider.fetchSnapshot()
            let calls = await client.calls
            XCTAssertEqual(calls, 0)
        }
        userDefaults.removeObject(forKey: GrokProvider.networkUsageEnabledKey)
    }
}

private struct BuildBillingStub: GrokBillingClient {
    let flag: String
    func fetchBilling() async throws -> Data {
        if flag == "failure" { throw GrokBillingError.httpStatus(503) }
        let flagField = flag == "null" ? "" : "\"isUnifiedBillingUser\":\(flag),"
        return Data("{\"config\":{\(flagField)\"creditUsagePercent\":37}}".utf8)
    }
}

private actor BuildBillingCounter: GrokBillingClient {
    var calls = 0
    func fetchBilling() async throws -> Data {
        calls += 1
        throw GrokBillingError.unexpectedResponse
    }
}
