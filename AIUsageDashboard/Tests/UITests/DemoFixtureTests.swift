import XCTest
@testable import AIUsageDashboardCore

/// `-TokeiProofFixture demo` (Debug only) feeds the website captures, so nothing in it may
/// identify this Mac or a person: no home-directory path, no `@` (e-mail addresses, and the
/// `<model>@<tier>` keys that carry real model routing), and every screen gets data.
final class DemoFixtureTests: XCTestCase {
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

    func testBadCostFixtureUsesRealProvidersAndKeepsValidDollars() async throws {
        for id: ProviderID in [.cline, .opencode] {
            let snapshot = try await DemoFixture.badCostSnapshot(for: id)
            XCTAssertEqual(snapshot.providerID, id)
            XCTAssertEqual(try XCTUnwrap(snapshot.costUsage?.amount), 1.75, accuracy: 0.0001)
            XCTAssertEqual(try XCTUnwrap(snapshot.costUsage?.dailyAmounts?.values.first), 1.75, accuracy: 0.0001)
            XCTAssertTrue(snapshot.warnings.isEmpty)
        }
    }

    func testBadCostFixtureLeavesNoNewPreferencesPlist() async throws {
        let preferences = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences", isDirectory: true)
        func fixturePlists() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: preferences.path).filter {
                $0.hasPrefix("tokei-bad-cost-") && $0.hasSuffix(".plist")
            })
        }
        let before = try fixturePlists()

        for _ in 0..<3 {
            _ = try await DemoFixture.badCostSnapshot(for: .opencode)
        }

        // Preferences writes run in cfprefsd; allow the old persistent-suite writes to land.
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(try fixturePlists().subtracting(before), [])
    }

    @MainActor
    func testBadCostFixturePreservesLaunchArguments() async throws {
        let store = UserDefaults.standard
        let before = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        let sentinel = "TokeiBadCostFixtureSentinel"
        var arguments = before
        arguments[sentinel] = "preserved"
        store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)

        _ = try await DemoFixture.badCostSnapshot(for: .opencode)

        XCTAssertEqual(store.volatileDomain(forName: UserDefaults.argumentDomain)[sentinel] as? String, "preserved")
    }

    func testEveryScreenHasDataToShow() {
        let snapshots = DemoFixture.snapshots(now: now, calendar: calendar)
        XCTAssertEqual(snapshots.map(\.providerID), [.claudeCode, .codex, .cursor, .gemini])
        for snapshot in snapshots {
            XCTAssertGreaterThan(snapshot.todayUsage.totalTokens ?? 0, 0, "\(snapshot.providerID) today")
            XCTAssertGreaterThanOrEqual(snapshot.dailyTotals?.count ?? 0, 30, "\(snapshot.providerID) trend")
            XCTAssertFalse(snapshot.hourlyTotals?.isEmpty ?? true, "\(snapshot.providerID) heatmap")
            XCTAssertFalse(snapshot.dailyModelUsage?.isEmpty ?? true, "\(snapshot.providerID) value by model")
        }
        XCTAssertEqual(Set(UtilizationEngine.utilizations(from: snapshots).map(\.providerID)),
                       [.claudeCode, .codex, .cursor, .gemini])
    }

    /// The captures show a full route: a recommendation with its reason, a runner-up, and a
    /// plan to avoid, with no stale reading.
    func testTheRouteShowsARecommendationARunnerUpAndAPlanToAvoid() {
        let plan = RoutePlan.make(snapshots: DemoFixture.snapshots(now: now, calendar: calendar), now: now)
        XCTAssertEqual(plan.rows.map(\.providerID), [.codex, .claudeCode, .gemini, .cursor])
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
