import XCTest
@testable import AIUsageDashboardCore

extension GrokProviderTests {
    func testUnavailableRefresherWritesNoBackoff() async throws {
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        await assertExpired(makeClient(refresher: NoopGrokLoginRefresher()))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: home.appendingPathComponent("grok-login-refresh-backoff.json").path
        ))

        let refresher = renewingRefresher()
        GrokStubProtocol.response = (Data(Self.creditsBody.utf8), 200)
        _ = try await makeClient(refresher: refresher, referenceDate: now.addingTimeInterval(60)).fetchBilling()
        let calls = await refresher.calls
        XCTAssertEqual(calls, 1)
    }

    func testFailedRefreshThatRewritesLoginStillBacksOff() async throws {
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        let auth = home.appendingPathComponent("auth.json")
        let modified = now.addingTimeInterval(30)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: auth.path)
        let refresher = StubGrokLoginRefresher {
            try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: auth.path)
            return false
        }
        let client = makeClient(refresher: refresher)
        await assertExpired(client)
        let attributes = try FileManager.default.attributesOfItem(atPath: auth.path)
        XCTAssertEqual(attributes[.modificationDate] as? Date, modified)
        await assertExpired(client)
        await assertExpired(makeClient(refresher: refresher, referenceDate: now.addingTimeInterval(59 * 60)))
        let calls = await refresher.calls
        XCTAssertEqual(calls, 1)
    }

    func testExpiredLoginIsRefreshedThroughTheCLIThenRead() async throws {
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        let refresher = renewingRefresher()
        GrokStubProtocol.response = (Data(Self.creditsBody.utf8), 200)
        let body = try await makeClient(refresher: refresher).fetchBilling()
        XCTAssertEqual(GrokBillingSummary.decode(body)?.quotaWindows(observedAt: now).count, 1)
        XCTAssertEqual(GrokStubProtocol.requests.count, 1)
        let calls = await refresher.calls
        XCTAssertEqual(calls, 1)
    }

    func testUnauthorizedResponseRefreshesOnceThenRetries() async throws {
        try writeAuth(expiresAt: "2026-06-20T00:00:00Z")
        let refresher = renewingRefresher()
        GrokStubProtocol.responses = [(Data(), 401), (Data(Self.creditsBody.utf8), 200)]
        let body = try await makeClient(refresher: refresher).fetchBilling()
        XCTAssertEqual(GrokBillingSummary.decode(body)?.quotaWindows(observedAt: now).count, 1)
        XCTAssertEqual(GrokStubProtocol.requests.map { $0.value(forHTTPHeaderField: "Authorization") },
                       ["Bearer fake-key", "Bearer renewed-fixture-key"])
        let calls = await refresher.calls
        XCTAssertEqual(calls, 1)
    }

    func testFailedRefreshStillReportsLoginExpired() async throws {
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        let refresher = StubGrokLoginRefresher { false }
        await assertExpired(makeClient(refresher: refresher))
        let calls = await refresher.calls
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(GrokStubProtocol.requests.isEmpty)
    }

    func testRefreshIsThrottled() async throws {
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        let refresher = renewingRefresher()
        GrokStubProtocol.response = (Data(Self.creditsBody.utf8), 200)
        let client = makeClient(refresher: refresher)
        _ = try await client.fetchBilling()
        // Expire the fixture again; a successful renewal still has a ten-minute throttle.
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        await assertExpired(client)
        let calls = await refresher.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(GrokStubProtocol.requests.count, 1)
    }

    func testRefreshFailureBacksOffForAnHourAcrossRelaunch() async throws {
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        let refresher = StubGrokLoginRefresher { false }
        await assertExpired(makeClient(refresher: refresher))
        await assertExpired(makeClient(refresher: refresher, referenceDate: now.addingTimeInterval(3599)))
        var calls = await refresher.calls
        XCTAssertEqual(calls, 1)
        await assertExpired(makeClient(refresher: refresher, referenceDate: now.addingTimeInterval(3601)))
        calls = await refresher.calls
        XCTAssertEqual(calls, 2)
    }

    func testChangedLoginModificationDateClearsFailureBackoff() async throws {
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        let refresher = StubGrokLoginRefresher { false }
        let client = makeClient(refresher: refresher)
        await assertExpired(client)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(30)], ofItemAtPath: home.appendingPathComponent("auth.json").path
        )
        await assertExpired(client)
        let calls = await refresher.calls
        XCTAssertEqual(calls, 2)
    }

    func testConcurrentFetchesRefreshOnce() async throws {
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        let refresher = renewingRefresher(paused: true)
        GrokStubProtocol.response = (Data(Self.creditsBody.utf8), 200)
        let client = makeClient(refresher: refresher)
        let first = Task { try await client.fetchBilling() }
        guard await refresher.waitUntilCalled() else {
            await refresher.release()
            _ = try? await first.value
            XCTFail("The first fetch did not start login refresh within 10 seconds")
            return
        }
        let second = Task { try await client.fetchBilling() }
        // Task creation does not guarantee the second fetch has read the expired login.
        // Keep the fixture rewrite paused until that fetch is awaiting the shared renewal.
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while await client.refreshWaiterCount == 0, ContinuousClock.now < deadline {
            do { try await Task.sleep(nanoseconds: 1_000_000) } catch { break }
        }
        let waiters = await client.refreshWaiterCount
        await refresher.release()
        let bodies = try await [first.value, second.value]
        XCTAssertEqual(waiters, 1, "The second fetch must join before refresh is released")
        XCTAssertTrue(bodies.allSatisfy { GrokBillingSummary.decode($0)?.usedPercent == 7.25 })
        let calls = await refresher.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(GrokStubProtocol.requests.count, 2)
    }

    func testSecond401AfterRefreshIsReportedAsHTTP401() async throws {
        try writeAuth(expiresAt: "2026-06-20T00:00:00Z")
        let refresher = renewingRefresher()
        GrokStubProtocol.response = (Data(), 401)
        do {
            _ = try await makeClient(refresher: refresher).fetchBilling()
            XCTFail("expected second HTTP 401")
        } catch let error as GrokBillingError {
            XCTAssertEqual(error, .httpStatus(401))
        }
        XCTAssertEqual(GrokStubProtocol.requests.count, 2)
        let calls = await refresher.calls
        XCTAssertEqual(calls, 1)
    }

    func testUnauthorizedDoesNotRetryTheSameKey() async throws {
        try writeAuth(expiresAt: "2026-06-20T00:00:00Z")
        GrokStubProtocol.response = (Data(), 401)
        await assertExpired(makeClient(refresher: StubGrokLoginRefresher { true }))
        XCTAssertEqual(GrokStubProtocol.requests.count, 1)
    }

    func testForbiddenDoesNotRefresh() async throws {
        try writeAuth(expiresAt: "2026-06-20T00:00:00Z")
        let refresher = renewingRefresher()
        GrokStubProtocol.response = (Data(), 403)
        do {
            _ = try await makeClient(refresher: refresher).fetchBilling()
            XCTFail("expected HTTP 403")
        } catch let error as GrokBillingError {
            XCTAssertEqual(error, .httpStatus(403))
        }
        let calls = await refresher.calls
        XCTAssertEqual(calls, 0)
    }

    func testCooldownPreventsRefreshEvenWithExpiredLogin() async throws {
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        let fixedNow = now
        try CooldownStore(cooldownURL: home.appendingPathComponent("cooldown.json"), now: { fixedNow })
            .persist(duration: 60)
        let refresher = renewingRefresher()
        do {
            _ = try await makeClient(refresher: refresher).fetchBilling()
            XCTFail("expected cooldown")
        } catch let error as GrokBillingError {
            XCTAssertEqual(error, .cooldownActive)
        }
        let calls = await refresher.calls
        XCTAssertEqual(calls, 0)
        XCTAssertTrue(GrokStubProtocol.requests.isEmpty)
    }

    func testExitZeroWithUnreadableLoginStillReportsExpired() async throws {
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        let auth = home.appendingPathComponent("auth.json")
        let refresher = StubGrokLoginRefresher {
            try? FileManager.default.removeItem(at: auth)
            return true
        }
        await assertExpired(makeClient(refresher: refresher))
        XCTAssertTrue(GrokStubProtocol.requests.isEmpty)
    }

    func testMissingCLIStillReportsExpired() async throws {
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        let refresher = CLIGrokLoginRefresher(home: home, environment: [:], candidates: [])
        XCTAssertFalse(refresher.isAvailable)
        await assertExpired(makeClient(refresher: refresher))
        XCTAssertTrue(GrokStubProtocol.requests.isEmpty)
    }

    func testDisabledUsageNeverRefreshesExpiredLogin() async throws {
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        let refresher = renewingRefresher()
        let snapshot = try await makeProvider(client: makeClient(refresher: refresher)).fetchSnapshot()
        XCTAssertTrue(snapshot.quotaWindows.isEmpty)
        let calls = await refresher.calls
        XCTAssertEqual(calls, 0)
        XCTAssertTrue(GrokStubProtocol.requests.isEmpty)
    }

    func testExitZeroWithoutRenewalStillReportsExpired() async throws {
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        await assertExpired(makeClient(refresher: StubGrokLoginRefresher { true }))
        XCTAssertTrue(GrokStubProtocol.requests.isEmpty)
    }

    private func renewingRefresher(paused: Bool = false) -> StubGrokLoginRefresher {
        let auth = home.appendingPathComponent("auth.json")
        return StubGrokLoginRefresher(paused: paused) {
            let store = """
            {"https://auth.x.ai::b1a00492-073a-47ea-816f-4c329264a828":
              {"key":"renewed-fixture-key","user_id":"u-fake","auth_mode":"oidc",
               "expires_at":"2026-06-20T00:00:00Z"}}
            """
            do { try Data(store.utf8).write(to: auth); return true } catch { return false }
        }
    }

    private func assertExpired(_ client: GrokBillingClientImpl) async {
        do {
            _ = try await client.fetchBilling()
            XCTFail("expected loginExpired")
        } catch let error as GrokBillingError {
            XCTAssertEqual(error, .loginExpired)
        } catch {
            XCTFail("unexpected error")
        }
    }
}

actor StubGrokLoginRefresher: GrokLoginRefresher {
    private let action: @Sendable () -> Bool
    private var paused: Bool
    private var resume: CheckedContinuation<Void, Never>?
    private(set) var calls = 0

    init(paused: Bool = false, action: @escaping @Sendable () -> Bool) {
        self.paused = paused
        self.action = action
    }

    func refresh() async -> Bool {
        calls += 1
        if paused { await withCheckedContinuation { resume = $0 } }
        return action()
    }

    func waitUntilCalled() async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while calls == 0, ContinuousClock.now < deadline {
            do { try await Task.sleep(nanoseconds: 1_000_000) } catch { return false }
        }
        return calls > 0
    }

    func release() {
        paused = false
        resume?.resume()
        resume = nil
    }
}

extension GrokProviderTests {
    func testBuildAndGrokShareOneLoginRenewalAndBillingEndpoint() async throws {
        try writeAuth(expiresAt: "2026-05-01T00:00:00Z")
        let suite = "shared-billing-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "cursorNetworkUsageEnabled")
        defaults.set(true, forKey: GrokProvider.networkUsageEnabledKey)
        let refresher = renewingRefresher()
        let body = "{\"config\":{\"isUnifiedBillingUser\":true,\"creditUsagePercent\":37}}"
        GrokStubProtocol.response = (Data(body.utf8), 200)
        let client = makeClient(refresher: refresher)
        let cursor = CursorProvider(
            stateDatabaseURL: home.appendingPathComponent("missing.vscdb"),
            limitsClient: .init(environment: { [:] }), grokBillingClient: client, userDefaults: defaults
        )
        let grok = GrokProvider(grokHome: home, client: client, userDefaults: defaults)
        async let buildSnapshot = cursor.fetchSnapshot()
        async let grokSnapshot = grok.fetchSnapshot()
        let both = try await [buildSnapshot, grokSnapshot]
        XCTAssertEqual(both.flatMap(\.quotaWindows).count, 2)
        XCTAssertEqual(SharedQuotaPool.deduplicated(both).flatMap(\.quotaWindows).count, 1)
        let calls = await refresher.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(GrokStubProtocol.requests.count, 2)
        XCTAssertTrue(GrokStubProtocol.requests.allSatisfy { $0.url == GrokBillingClientImpl.billingURL })
    }
}
