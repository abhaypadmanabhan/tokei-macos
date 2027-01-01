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
    func testFamilyAllowanceProofStates() throws {
        let store = UserDefaults.standard
        let before = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        for variant in ["shared", "separate", "unknown"] {
            var arguments = before
            arguments["TokeiDemoCursorPool"] = variant
            store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            let raw = DemoFixture.snapshots(now: now, calendar: calendar)
            let snapshots = SharedQuotaPool.deduplicated(raw, now: now)
            let family = snapshots.filter { [.grok, .cursor].contains($0.providerID) }
            let windows = family.flatMap(\.quotaWindows)
            XCTAssertEqual(windows.count, variant == "shared" ? 1 : 2)
            let grok = try XCTUnwrap(family.first { $0.providerID == .grok })
            let grokDetail = ProviderDetailQuota(snapshot: grok, snapshots: snapshots, now: now)
            if variant != "shared" {
                XCTAssertFalse(grok.quotaWindows.contains { $0.bucketKey == SharedQuotaPool.superGrokBucketKey })
                XCTAssertFalse(grokDetail.windows.contains { $0.label == "Grok family pool" })
                XCTAssertNotEqual(SharedQuotaPool.disclosure(in: snapshots), SharedQuotaPool.members)
            }
            let build = try XCTUnwrap(family.first { $0.providerID == .cursor })
            let detail = ProviderDetailQuota(snapshot: build, snapshots: snapshots, now: now)
            XCTAssertEqual(detail.windows.count, 1)
            if variant == "shared" {
                XCTAssertEqual(windows.first?.label, "Grok family pool")
                XCTAssertEqual(windows.first?.used, 33)
                XCTAssertEqual(SharedQuotaPool.members, "Grok, Grok Bot, Grok Build")
                XCTAssertEqual(detail.windows.first?.resetAt, windows.first?.resetAt)
                XCTAssertTrue(build.warnings.contains { $0.message.contains("shared with Grok; counted once there") })
            } else {
                XCTAssertFalse(build.warnings.contains { $0.message.contains("counted once") })
                XCTAssertEqual(build.quotaWindows.first?.label, "Grok Build credits")
                XCTAssertEqual(detail.familyDisclosure, variant == "unknown" ? SharedQuotaPool.unknownNotice : nil)
            }
        }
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
                $0.level == .warning && $0.message == "Grok Build keeps its sign-in encrypted in the macOS keychain, "
                    + "so Tokei can't read Grok Build usage online."
                    + " Your Super plan uses the shared Grok family pool; turn on Grok usage to see it."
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

extension DemoFixtureTests {
    func testBlockedRouteFixtureExplainsWhyClaudeWasteRoutesToCodex() throws {
        let store = UserDefaults.standard
        let before = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        var arguments = before
        arguments["TokeiDemoRoute"] = "blocked"
        store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let snapshots = DemoFixture.snapshots(now: now, calendar: calendar)
        let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: snapshots, now: now, calendar: calendar))
        XCTAssertEqual(briefing.window.providerID, .claudeCode)
        XCTAssertEqual(briefing.window.windowType, .weekly)
        XCTAssertEqual(briefing.window.unusedPercent, 60)
        XCTAssertEqual(RoutePlan.make(snapshots: snapshots, now: now).recommendation?.providerID, .codex)
        XCTAssertTrue(briefing.routeAdvice.hasPrefix("Its 5-hour window is nearly full until "))
        XCTAssertTrue(briefing.routeAdvice.hasSuffix(", so start with Codex."))
    }

    func testEmptyFixtureNeverLabelsProviderWindowsAsGrokBuildCredits() {
        let snapshots = DemoFixture.emptySnapshots(now: now, calendar: calendar)
        XCTAssertFalse(snapshots.isEmpty)
        for snapshot in snapshots + DemoFixture.snapshots(now: now, calendar: calendar) {
            XCTAssertFalse(snapshot.displayName.localizedCaseInsensitiveContains("Cursor"),
                           "Provider: \(snapshot.providerID)")
        }
        for snapshot in snapshots {
            let windows = snapshot.quotaWindows + (snapshot.accounts ?? []).flatMap(\.quotaWindows)
            for window in windows {
                XCTAssertNotEqual(window.label, "Grok Build credits", "Provider: \(snapshot.providerID)")
            }
        }
    }

    @MainActor
    func testEmptyFixtureHasZeroActivityLiveQuotasAndFailureAfterRefresh() async throws {
        let store = UserDefaults.standard
        let before = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        var arguments = before
        arguments["TokeiProofFixture"] = "empty"
        store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        XCTAssertTrue(DemoFixture.isActive)
        testTheFixtureHoldsNoHomePathNoAtSignAndNoUserName()
        let model = DemoFixture.viewModel()
        await model.refresh()
        XCTAssertEqual(model.snapshots.map(\.providerID).sorted { $0.rawValue < $1.rawValue },
                       [ProviderID.claudeCode, .codex, .cursor, .gemini, .antigravity]
                        .sorted { $0.rawValue < $1.rawValue })
        let burn = BurnBoard(viewModel: model).snapshot
        XCTAssertEqual(burn.today.tokens, 0)
        XCTAssertEqual(burn.today.valueUSD ?? 0, 0)
        XCTAssertFalse(burn.today.goalHit)
        XCTAssertEqual(burn.streak.current, 0)
        XCTAssertFalse(burn.streak.todayHit)
        XCTAssertTrue(burn.expiring.isEmpty)
        XCTAssertTrue(burn.moments.isEmpty)
        for snapshot in model.snapshots {
            XCTAssertEqual(snapshot.todayUsage.totalTokens, 0)
            XCTAssertTrue(snapshot.dailyTotals?.values.allSatisfy { $0 == 0 } ?? false)
            if snapshot.providerID == .antigravity {
                XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .requestFailed)
            } else {
                XCTAssertFalse(snapshot.quotaWindows.isEmpty)
            }
            XCTAssertEqual(DemoFixture.defaults["provider_hidden_\(snapshot.providerID.rawValue)"] as? Bool, false)
        }
    }
}

extension DemoFixtureTests {
    @MainActor
    func testSeparateFamilyResetsStayEqualAcrossStaggeredFetchesInBothOrders() async throws {
        let store = UserDefaults.standard
        let before = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        var arguments = before
        arguments["TokeiDemoCursorPool"] = "separate"
        store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        var recommendations: [ProviderID] = []
        for order: [ProviderID] in [[.grok, .cursor], [.cursor, .grok]] {
            let model = DemoFixture.viewModel()
            await model.refresh()
            let first = try XCTUnwrap(model.snapshots.first { $0.providerID == order[0] })
            try await Task.sleep(for: .milliseconds(50))
            await model.refresh()
            let second = try XCTUnwrap(model.snapshots.first { $0.providerID == order[1] })
            XCTAssertEqual(try XCTUnwrap(first.quotaWindows.first?.resetAt),
                           try XCTUnwrap(second.quotaWindows.first?.resetAt))
            XCTAssertGreaterThan(try XCTUnwrap(second.quotaWindows.first?.observedAt),
                                 try XCTUnwrap(first.quotaWindows.first?.observedAt))
            recommendations.append(try XCTUnwrap(RoutePlan.make(
                snapshots: [first, second], now: Date()).recommendation?.providerID))
        }
        XCTAssertEqual(recommendations.first, recommendations.last)
    }
}
