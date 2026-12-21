import XCTest
@testable import AIUsageDashboardCore

/// `-TokeiProofFixture demo` (Debug only) feeds the website captures, so nothing in it may
/// identify this Mac or a person: no home-directory path, no `@` (e-mail addresses, and the
/// `<model>@<tier>` keys that carry real model routing), and every screen gets data.
final class DemoFixtureTests: XCTestCase {
    @MainActor
    func testFailedFirstSyncDemoUsesProviderDisplayName() async throws {
        let store = UserDefaults.standard
        let before = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        var arguments = before
        arguments["TokeiProofFixture"] = "demo"
        arguments["TokeiDemoStatus"] = "firstSyncFailed"
        store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let model = DemoFixture.viewModel()
        await model.refresh()
        let cursor = try XCTUnwrap(model.snapshot(for: .cursor))
        XCTAssertEqual(cursor.displayName, "Cursor")
        XCTAssertEqual(cursor.authStatus, .error)
        XCTAssertNil(cursor.lastSyncedAt)
        XCTAssertNil(cursor.todayUsage.totalTokens)
    }

    @MainActor
    func testFailedFirstSyncDemoHasAnEmptyGoalRing() throws {
        let store = UserDefaults.standard
        let before = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        store.setVolatileDomain([
            "TokeiProofFixture": "demo", "TokeiDemoStatus": "firstSyncFailed"
        ], forName: UserDefaults.argumentDomain)
        let board = BurnBoard(viewModel: DashboardViewModel(now: { self.now }))
        XCTAssertNil(board.snapshot.today.progress)
        XCTAssertNil(board.snapshot.today.valueUSD)
        XCTAssertNil(board.snapshot.today.goal)
        XCTAssertEqual(BurnCopy.progressText(board.snapshot.today.progress), "—")
        XCTAssertNil(board.celebration)

        store.setVolatileDomain(["TokeiProofFixture": "demo"], forName: UserDefaults.argumentDomain)
        XCTAssertEqual(BurnDebug.fixedSnapshot(now: now)?.today.valueUSD, 14.62,
                       "The successful demo keeps its sample")
        store.setVolatileDomain(["TokeiDemoStatus": "firstSyncFailed"], forName: UserDefaults.argumentDomain)
        XCTAssertNil(BurnDebug.fixedSnapshot(now: now), "The failure switch only changes the demo")
    }

    /// Friday 2026-11-13 15:00:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_794_582_000)

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// Every string reachable from `value`, through structs, enums, optionals, arrays and
    /// dictionaries, so a field added to a model later is checked without editing this test.
    private func strings(in value: Any) -> [String] {
        if let string = value as? String { return [string] }
        if let url = value as? URL { return [url.path] }
        return Mirror(reflecting: value).children.flatMap { strings(in: $0.value) }
    }

    func testTheFixtureHoldsNoHomePathNoAtSignAndNoUserName() {
        let all = strings(in: DemoFixture.snapshots(now: now, calendar: calendar))
            + DemoFixture.defaults.keys + DemoFixture.defaults.values.flatMap { strings(in: $0) }
            + DemoFixture.paceBaselines.keys
        XCTAssertGreaterThan(all.count, 50, "the walk must reach the model keys and labels")
        let home = NSHomeDirectory()
        let user = NSUserName()
        for string in all {
            XCTAssertFalse(string.contains(home), "home path in \(string)")
            XCTAssertFalse(string.contains("/Users/"), "user path in \(string)")
            XCTAssertFalse(string.contains("@"), "@ in \(string)")
            XCTAssertFalse(string.localizedCaseInsensitiveContains(user), "user name in \(string)")
        }
    }

    @MainActor
    func testMissingDurationFixtureKeepsCursorQuotaButHasNoPace() throws {
        let store = UserDefaults.standard
        let before = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        var arguments = before
        arguments["TokeiDemoCursorPace"] = "missing-duration"
        store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let snapshots = DemoFixture.snapshots(now: now, calendar: calendar)
        let cursor = try XCTUnwrap(snapshots.first { $0.providerID == .cursor })
        let window = try XCTUnwrap(cursor.quotaWindows.first)
        XCTAssertEqual(window.used, 88)
        XCTAssertNil(window.windowDuration)
        let model = DashboardViewModel(now: { self.now })
        model.snapshots = snapshots
        let utilization = try XCTUnwrap(model.gaugeUtilizations.first { $0.providerID == .cursor })
        XCTAssertEqual(utilization.usedPercent, 88)
        XCTAssertNil(model.pace(for: utilization), "Unknown duration means no mark, never a neutral mark")
    }

    @MainActor
    func testCacheUpgradeProofShowsRefreshLineOnlyForAnExplicitDemoSwitch() throws {
        let suite = "tokei.proof-cache-upgrade." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        let before = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        let model = DashboardViewModel(now: { self.now })
        let cases: [(arguments: [String: String], expected: Bool)] = [
            (["TokeiProofFixture": "demo", "TokeiProofCacheUpgrade": "YES"], true),
            (["TokeiProofFixture": "demo"], false),
            (["TokeiProofFixture": "demo", "TokeiProofCacheUpgrade": "NO"], false),
            (["TokeiProofCacheUpgrade": "YES"], false),
            (["TokeiProofFixture": "other", "TokeiProofCacheUpgrade": "YES"], false)
        ]
        for (arguments, expected) in cases {
            store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            let upgrade = DemoFixture.proofCacheUpgrade(in: store)
            XCTAssertEqual(upgrade, expected, "\(arguments)")
            let freshness = PopoverFreshness(viewModel: model, now: now, lowPower: false,
                refreshingAfterUpdate: upgrade, completedAt: nil)
            if expected {
                XCTAssertEqual(freshness.line, "Refreshing after update…")
            } else {
                XCTAssertNotEqual(freshness.line, "Refreshing after update…")
            }
        }
    }

    func testDemoStillHasMorningWasteCandidate() {
        XCTAssertFalse(MorningBriefing.candidates(
            snapshots: DemoFixture.snapshots(now: now, calendar: calendar), now: now).isEmpty)
    }

    func testEveryScreenHasDataToShow() {
        let snapshots = DemoFixture.snapshots(now: now, calendar: calendar)
        XCTAssertEqual(snapshots.map(\.providerID), [.claudeCode, .codex, .cursor, .gemini])
        for snapshot in snapshots {
            if snapshot.providerID == .gemini {
                XCTAssertNil(snapshot.todayUsage.totalTokens, "Idle paid plan has no usage today")
            } else {
                XCTAssertGreaterThan(snapshot.todayUsage.totalTokens ?? 0, 0, "\(snapshot.providerID) today")
            }
            XCTAssertGreaterThanOrEqual(snapshot.dailyTotals?.count ?? 0,
                                        snapshot.providerID == .gemini ? 28 : 30, "\(snapshot.providerID) trend")
            XCTAssertFalse(snapshot.hourlyTotals?.isEmpty ?? true, "\(snapshot.providerID) heatmap")
            XCTAssertFalse(snapshot.dailyModelUsage?.isEmpty ?? true, "\(snapshot.providerID) value by model")
        }
        XCTAssertEqual(Set(UtilizationEngine.utilizations(from: snapshots).map(\.providerID)),
                       [.claudeCode, .codex, .cursor, .gemini])
    }

    @MainActor
    func testDemoHasOnePaidPlanIdleForSixDays() throws {
        let suite = "DemoIdlePlan-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer {
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            defaults.removePersistentDomain(forName: suite)
        }
        DemoFixture.installDefaults(into: defaults)
        let now = self.now
        let model = DashboardViewModel(calendar: calendar, now: { now }, burnDefaults: defaults)
        model.snapshots = DemoFixture.snapshots(now: now, calendar: calendar)
        XCTAssertEqual(model.snapshots.first { $0.providerID == .gemini }?.quotaWindows.first?.used, 0)
        XCTAssertEqual(model.overviewIdlePaidPlans.map(\.text),
                       ["Gemini: paid $20/month, not used in 6 days"])
    }

    /// The captures show a full route: a recommendation with its reason, a runner-up, and a
    /// plan to avoid, with no stale reading.
    func testTheRouteShowsARecommendationARunnerUpAndAPlanToAvoid() {
        let plan = RoutePlan.make(snapshots: DemoFixture.snapshots(now: now, calendar: calendar), now: now)
        XCTAssertEqual(plan.rows.map(\.providerID), [.codex, .gemini, .claudeCode, .cursor])
        XCTAssertEqual(plan.recommendation?.providerID, .codex)
        XCTAssertNotNil(plan.recommendation?.expiringAt)
        XCTAssertEqual(plan.rows.last?.disposition, .avoid)
        XCTAssertTrue(plan.unknown.isEmpty)
        // The captures' tile and drill-in chips stay on Codex under the human quieting rule.
        let snapshots = DemoFixture.snapshots(now: now, calendar: calendar)
        let route = RouteSuggestion.make(plan, snapshots: snapshots, now: now)
        XCTAssertEqual(RouteSuggestion.chipTarget(route, utilizations: UtilizationEngine.utilizations(from: snapshots), now: now), .codex)
    }

    @MainActor
    func testQuotaDisclosureFixtureHasFiveLiveRowsAndRefreshKeepsThem() async throws {
        let store = UserDefaults.standard
        let before = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        var arguments = before
        arguments["TokeiDemoQuotaRows"] = "five"
        store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let snapshots = DemoFixture.snapshots(now: now, calendar: calendar)
        XCTAssertEqual(snapshots.map(\.providerID), [.claudeCode, .codex, .cursor, .gemini, .grok])
        XCTAssertEqual(Set(UtilizationEngine.utilizations(from: snapshots).map(\.providerID)),
                       [.claudeCode, .codex, .cursor, .gemini, .grok])
        XCTAssertEqual(DemoFixture.defaults["provider_hidden_grok"] as? Bool, false)
        let model = DemoFixture.viewModel()
        await model.refresh()
        XCTAssertEqual(Set(model.snapshots.map(\.providerID)), [.claudeCode, .codex, .cursor, .gemini, .grok])
        XCTAssertNil(model.errorMessage)
    }

    @MainActor
    func testChartProvidersFixtureShowsDailyUsageAndSurvivesRefresh() async throws {
        let store = UserDefaults.standard
        let before = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        var arguments = before
        arguments["TokeiDemoChartProviders"] = "all"
        store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)

        let snapshots = DemoFixture.snapshots(now: now, calendar: calendar)
        XCTAssertEqual(snapshots.map(\.providerID), [.claudeCode, .codex, .cursor, .gemini, .copilot, .grok])
        for id in [ProviderID.copilot, .grok] {
            let snapshot = try XCTUnwrap(snapshots.first { $0.providerID == id })
            XCTAssertGreaterThanOrEqual(snapshot.dailyTotals?.count ?? 0, 30)
            XCTAssertGreaterThan(snapshot.todayUsage.totalTokens ?? 0, 0)
            XCTAssertEqual(DemoFixture.defaults["provider_hidden_\(id.rawValue)"] as? Bool, false)
        }
        let model = DemoFixture.viewModel()
        await model.refresh()
        XCTAssertEqual(Set(model.snapshots.map(\.providerID)), Set(snapshots.map(\.providerID)))
        for id in [ProviderID.copilot, .grok] {
            XCTAssertFalse(model.snapshots.first { $0.providerID == id }?.dailyTotals?.isEmpty ?? true)
        }
        XCTAssertNil(model.errorMessage)
    }

    @MainActor
    func testEncryptedSuperPoolFixtureSupportsLiveAndMissingProof() throws {
        let store = UserDefaults.standard
        let before = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        for variant in ["live", "missing"] {
            var arguments = before
            arguments["TokeiDemoCursorPool"] = variant
            store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            let snapshots = DemoFixture.snapshots(now: now, calendar: calendar)
            let cursor = try XCTUnwrap(snapshots.first { $0.providerID == .cursor })
            XCTAssertTrue(cursor.quotaWindows.isEmpty)
            XCTAssertTrue(cursor.warnings.contains { $0.message == SharedQuotaPool.superGrokNotice })
            XCTAssertTrue(cursor.warnings.contains {
                $0.level == .warning && $0.message == "Cursor keeps its sign-in encrypted in the macOS keychain, "
                    + "so Tokei can't read Cursor usage online."
                    + " Your Super plan uses the shared SuperGrok pool; turn on Grok usage to see it."
            })
            XCTAssertEqual(DemoFixture.defaults["provider_hidden_grok"] as? Bool, false)
            let model = DashboardViewModel(now: { self.now })
            model.snapshots = snapshots
            XCTAssertEqual(model.sharedPoolReading(for: .cursor)?.usedPercent, variant == "live" ? 33 : nil)
            XCTAssertFalse(model.gaugeUtilizations.contains { $0.providerID == .cursor })
        }
    }

    /// Sync now, a retry or any other refresh during a demo run shows the demo again: the
    /// demo view model's engine reads only the demo agents.
    @MainActor
    func testARefreshDuringTheDemoShowsTheDemoAgain() async {
        let model = DemoFixture.viewModel()
        await model.refresh()
        XCTAssertEqual(Set(model.snapshots.map(\.providerID)), [.claudeCode, .codex, .cursor, .gemini])
        XCTAssertEqual(model.snapshots.first { $0.providerID == .codex }?.quotaWindows.first?.source, "demo fixture")
        XCTAssertNil(model.errorMessage)
    }

    /// The argument domain is never saved: installing the demo settings changes what this run
    /// reads and leaves the stored preferences alone.
    func testInstallingTheDemoSettingsLeavesSavedPreferencesAlone() throws {
        let suite = "DemoFixtureTests.\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        store.set(42.0, forKey: "maxxer.planCost.claude_code")
        let before = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }

        DemoFixture.installDefaults(into: store)

        XCTAssertEqual(store.double(forKey: "maxxer.planCost.claude_code"), 100)
        XCTAssertEqual(store.persistentDomain(forName: suite)?["maxxer.planCost.claude_code"] as? Double, 42)
    }
}
