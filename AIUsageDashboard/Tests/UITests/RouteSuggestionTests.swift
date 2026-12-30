import XCTest
@testable import AIUsageDashboardCore

/// "Send work here next" (WP-C AC 1): every state has real words, the row and the chips name
/// the plan `RoutePlan` (and so `get_route`) recommends, and the copy follows §3.
final class RouteSuggestionTests: XCTestCase {
    /// Friday 2026-11-13 15:00:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_794_582_000)

    private func snapshot(
        _ id: ProviderID, _ type: QuotaWindowType = .weekly, used: Double, resetIn: TimeInterval = 3 * 86_400,
        observedAgo: TimeInterval = 60, label: String? = nil
    ) -> ProviderSnapshot {
        let duration: TimeInterval = type == .fiveHour ? 5 * 3_600 : 7 * 86_400
        return ProviderSnapshot(
            providerID: id, displayName: id.rawValue, authStatus: .authenticated,
            quotaWindows: [QuotaWindow(
                providerID: id, type: type, used: used, limit: 100, remaining: 100 - used,
                resetAt: now.addingTimeInterval(resetIn), confidence: .providerReported, source: "test",
                label: label, observedAt: now.addingTimeInterval(-observedAgo), windowDuration: duration
            )],
            todayUsage: .unavailable, weekUsage: .unavailable
        )
    }

    private func suggestion(_ snapshots: [ProviderSnapshot]) -> (RouteSuggestion, RoutePlan) {
        let plan = RoutePlan.make(snapshots: snapshots, now: now)
        return (RouteSuggestion.make(plan, snapshots: snapshots, now: now), plan)
    }

    func testCLICommandsMatchEachSupportedProvider() {
        let expected: [ProviderID: String] = [
            .codex: "codex", .claudeCode: "claude", .cursor: "cursor-agent",
            .gemini: "gemini", .grok: "grok", .opencode: "opencode"
        ]
        for provider in ProviderID.allCases {
            XCTAssertEqual(ProviderMetadata.cliCommand(for: provider), expected[provider], provider.rawValue)
        }
    }

    func testCopyCommandIsOnlyAvailableForARecommendedCLI() {
        let cases: [[ProviderSnapshot]] = [
            [],
            [snapshot(.codex, used: 20)],
            [snapshot(.codex, used: 20, observedAgo: 7_200), snapshot(.claudeCode, used: 30, observedAgo: 7_200)],
            [snapshot(.codex, used: 96), snapshot(.claudeCode, used: 95)]
        ]
        for snapshots in cases {
            XCTAssertNil(suggestion(snapshots).0.copyCommand)
        }
        let route = suggestion([snapshot(.codex, used: 10), snapshot(.claudeCode, used: 60)]).0
        XCTAssertEqual(route.target, .codex)
        XCTAssertEqual(route.copyCommand, "codex")
        for provider: ProviderID in [.copilot, .antigravity, .cline] {
            let unsupported = RouteSuggestion(
                state: .recommend, title: provider.rawValue, window: nil, detail: "",
                target: provider, others: []
            )
            XCTAssertNil(unsupported.copyCommand)
        }
    }

    func testDisclosureCopyNamesMoreOnlyWhenARecommendationIsShown() {
        XCTAssertEqual(RouteSuggestion.moreLabel(state: .recommend, count: 1), "Show 1 more")
        XCTAssertEqual(RouteSuggestion.moreLabel(state: .recommend, count: 2), "Show 2 more")
        for state: RouteSuggestion.State in [.onlyOne, .none, .waiting, .allNearlyUsedUp] {
            XCTAssertEqual(RouteSuggestion.moreLabel(state: state, count: 1), "Show 1 plan")
            XCTAssertEqual(RouteSuggestion.moreLabel(state: state, count: 3), "Show 3 plans")
        }
    }

    func testARecommendationNamesThePlanItsWindowAndReasonAndTheNextTwo() {
        let (route, plan) = suggestion([
            snapshot(.claudeCode, used: 40),
            snapshot(.codex, .fiveHour, used: 20, resetIn: 41 * 60),
            snapshot(.cursor, .monthly, used: 92, resetIn: 9 * 86_400),
            snapshot(.gemini, .daily, used: 30, resetIn: 14 * 3_600)
        ])
        XCTAssertEqual(route.state, .recommend)
        XCTAssertEqual(route.title, "Codex")
        XCTAssertEqual(route.window, "5-hour")
        XCTAssertEqual(plan.recommendation?.reason, "Use this plan before unused capacity resets in 41m.")
        XCTAssertEqual(route.detail,
                       "80% left in its tightest window. Use this plan before unused capacity resets in 41 minutes.")
        XCTAssertEqual(route.others.count, 2, "the next two on demand, not every plan")
        XCTAssertEqual(route.others.map(\.providerID), Array(plan.rows.dropFirst().prefix(2).map(\.providerID)))
        XCTAssertEqual(route.spoken, "Send work here next: Codex, 5-hour window. "
                       + "80% left in its tightest window. Use this plan before unused capacity resets in 41 minutes.")
    }

    /// Codex's weekly window is its tightest, but the 5-hour one is about to reset unused,
    /// which is the reason given: keep the percentage beside its own weekly window.
    func testTheRowNamesTheWindowItsPercentageBelongsTo() {
        var codex = snapshot(.codex, .fiveHour, used: 20, resetIn: 41 * 60)
        codex = ProviderSnapshot(
            providerID: .codex, displayName: "Codex", authStatus: .authenticated,
            quotaWindows: codex.quotaWindows + snapshot(.codex, .weekly, used: 36).quotaWindows,
            todayUsage: .unavailable, weekUsage: .unavailable
        )
        let snapshots = [snapshot(.claudeCode, used: 40), codex]
        let plan = RoutePlan.make(snapshots: snapshots, now: now)
        XCTAssertEqual(plan.recommendation?.windowType, .weekly, "precondition: the row carries the tightest window")
        let route = RouteSuggestion.make(plan, snapshots: snapshots, now: now)
        XCTAssertEqual(route.window, "Weekly")
        XCTAssertEqual(route.detail,
                       "64% left in its weekly window. Use its 5-hour window "
                       + "before unused capacity resets in 41 minutes.")
        XCTAssertEqual(route.spoken, "Send work here next: Codex, Weekly window. "
                       + "64% left in its weekly window. Use its 5-hour window "
                       + "before unused capacity resets in 41 minutes.")
        for text in [route.detail, route.spoken] {
            XCTAssertFalse(text.contains("64% left in its 5-hour window"), text)
        }
        XCTAssertFalse("\(route.title) \(route.window ?? "") · 64% left".contains("5-hour · 64%"))
    }

    func testPopoverLinesFitTheirShortForm() {
        let (route, _) = suggestion([
            snapshot(.codex, .fiveHour, used: 20, resetIn: 41 * 60), snapshot(.claudeCode, used: 58, resetIn: 2 * 3_600 + 9 * 60),
            snapshot(.cursor, .monthly, used: 92)
        ])
        XCTAssertEqual(route.others.map(\.shortStatus), ["42% left · 2h 9m", "Avoid · 8% left"])
    }

    /// The row's `target` is always the plan's recommendation, and only when the row recommends;
    /// a chip, when shown, is that same plan.
    func testTheChipTargetIsAlwaysThePlansRecommendation() {
        let cases: [[ProviderSnapshot]] = [
            [snapshot(.claudeCode, used: 40), snapshot(.codex, used: 10)],
            [snapshot(.claudeCode, used: 95), snapshot(.codex, used: 10)],
            [snapshot(.claudeCode, used: 95), snapshot(.codex, used: 90)],
            [snapshot(.claudeCode, used: 20)],
            []
        ]
        for snapshots in cases {
            let (route, plan) = suggestion(snapshots)
            if route.state == .recommend {
                XCTAssertEqual(route.target, plan.recommendation?.providerID)
            } else {
                XCTAssertNil(route.target)
            }
            let chip = RouteSuggestion.chipTarget(route, utilizations: UtilizationEngine.utilizations(from: snapshots), now: now)
            XCTAssertTrue(chip == nil || chip == route.target, "a chip never names another plan")
        }
    }

    // MARK: Chips (review r1 S1): the row always recommends; a chip keeps the human quieting rule.

    private func chip(_ snapshots: [ProviderSnapshot]) -> (row: RouteSuggestion, chip: ProviderID?) {
        let (route, _) = suggestion(snapshots)
        return (route, RouteSuggestion.chipTarget(route, utilizations: UtilizationEngine.utilizations(from: snapshots), now: now))
    }

    func testTwoEqualPlansGetARecommendationButNoChip() {
        let (row, chip) = chip([snapshot(.claudeCode, used: 30), snapshot(.codex, used: 30)])
        XCTAssertEqual(row.state, .recommend)
        XCTAssertNotNil(row.target)
        XCTAssertNil(chip)
    }

    func testNearlySpentPlansOnePointApartGetNoChip() {
        let (row, chip) = chip([snapshot(.claudeCode, used: 83), snapshot(.codex, used: 84)])
        XCTAssertEqual(row.state, .recommend)
        XCTAssertNil(chip)
    }

    func testAClearSpreadPutsTheChipOnTheRowsPlan() {
        let (row, chip) = chip([snapshot(.claudeCode, used: 72), snapshot(.codex, used: 20)])
        XCTAssertEqual(row.target, .codex)
        XCTAssertEqual(chip, .codex)
    }

    func testOnePlanGetsNoChip() {
        XCTAssertNil(chip([snapshot(.claudeCode, used: 30)]).chip)
    }

    func testAnAvoidedPlanSaysAvoidInItsLine() {
        let (route, _) = suggestion([snapshot(.claudeCode, used: 40), snapshot(.cursor, .monthly, used: 92)])
        XCTAssertEqual(route.state, .recommend)
        XCTAssertEqual(route.others.first?.avoid, true)
        XCTAssertEqual(route.others.first?.status, "Avoid · 8% left · resets in 3d")
    }

    func testNoPlansSaysWhatWouldChangeIt() {
        let (route, _) = suggestion([])
        XCTAssertEqual(route.state, .none)
        XCTAssertEqual(route.title, "No plan to compare yet")
        XCTAssertNil(route.target)
    }

    func testOnePlanHasNothingToChooseBetween() {
        let (route, _) = suggestion([snapshot(.claudeCode, used: 30)])
        XCTAssertEqual(route.state, .onlyOne)
        XCTAssertEqual(route.detail, "With one plan there is nothing to choose between. Claude Code has 70% left.")
    }

    func testStaleReadingsAreNeverRecommended() {
        let (route, _) = suggestion([
            snapshot(.claudeCode, used: 10, observedAgo: 2 * 3_600),
            snapshot(.codex, used: 20, observedAgo: 2 * 3_600)
        ])
        XCTAssertEqual(route.state, .waiting)
        XCTAssertEqual(route.title, "Waiting for fresh readings")
    }

    func testAFreshPlanBesideAStaleOneSaysSo() {
        let (route, _) = suggestion([
            snapshot(.claudeCode, used: 10, observedAgo: 2 * 3_600), snapshot(.codex, used: 20)
        ])
        XCTAssertEqual(route.state, .onlyOne)
        XCTAssertTrue(route.detail.hasSuffix("One other plan has no fresh reading."), route.detail)
    }

    func testEveryPlanNearlyUsedUpNamesTheFirstToResetAndNeverPointsAtCredits() {
        let (route, _) = suggestion([
            snapshot(.claudeCode, .fiveHour, used: 96, resetIn: 2 * 3_600 + 10 * 60),
            snapshot(.codex, used: 91, resetIn: 2 * 86_400)
        ])
        XCTAssertEqual(route.state, .allNearlyUsedUp)
        XCTAssertEqual(route.title, "Every plan is nearly used up")
        XCTAssertEqual(route.detail, "The first to reset is Claude Code, in 2h 10m.")
        XCTAssertNil(route.target)
        for word in ["credit", "overage", "buy", "upgrade", "extra usage"] {
            XCTAssertFalse(route.detail.localizedCaseInsensitiveContains(word), word)
        }
    }

    /// §3: sentence case, no em dash, in every state's words.
    func testCopyHasNoEmDashAndStartsInSentenceCase() {
        let all: [[ProviderSnapshot]] = [
            [], [snapshot(.claudeCode, used: 30)], [snapshot(.claudeCode, used: 10, observedAgo: 7_200)],
            [snapshot(.claudeCode, used: 96), snapshot(.codex, used: 91)],
            [snapshot(.claudeCode, used: 40), snapshot(.codex, used: 10), snapshot(.cursor, used: 92)]
        ]
        for snapshots in all {
            let (route, _) = suggestion(snapshots)
            for text in [RouteSuggestion.heading, route.title, route.detail, route.spoken] + route.others.map(\.status) {
                XCTAssertFalse(text.contains("\u{2014}"), text)
                XCTAssertEqual(text.first.map { String($0) }, text.first.map { String($0).uppercased() }, text)
            }
            XCTAssertNotEqual(RouteSuggestion.heading, RouteSuggestion.heading.uppercased())
        }
    }

    func testDurationsReadCompactly() {
        XCTAssertEqual(RouteSuggestion.duration(41 * 60), "41m")
        XCTAssertEqual(RouteSuggestion.duration(2 * 3_600), "2h")
        XCTAssertEqual(RouteSuggestion.duration(3 * 86_400 + 6 * 3_600), "3d 6h")
        XCTAssertEqual(RouteSuggestion.duration(20), "under a minute")
    }
}

extension RouteSuggestionTests {
    func testOneLabelledExpiringWindowUsesTheSameNameThroughout() {
        let (route, _) = suggestion([
            snapshot(.grok, used: 33, resetIn: 86_400, label: "Grok family pool"),
            snapshot(.claudeCode, used: 40)
        ])
        XCTAssertEqual(route.target, .grok)
        XCTAssertEqual(route.window, "Grok family pool")
        XCTAssertEqual(route.detail,
                       "67% left in its tightest window. Use this plan before unused capacity resets in 24 hours.")
        XCTAssertFalse(route.detail.contains("weekly window"), route.detail)
    }

    func testDifferentLabelledExpiringWindowKeepsItsOwnName() {
        let grok = labelledGrokWindows(shortResetIn: 41 * 60)
        let (route, _) = suggestion([grok, snapshot(.claudeCode, used: 40)])
        XCTAssertEqual(route.target, .grok)
        XCTAssertEqual(route.window, "Grok family pool")
        XCTAssertEqual(route.detail, "67% left in its Grok family pool window. Use its fast requests window "
                       + "before unused capacity resets in 41 minutes.")
    }

    func testTiedExpiringWindowsPreferTheTightestInEitherOrder() {
        let grok = labelledGrokWindows(shortResetIn: 86_400)
        for windows in [grok.quotaWindows, Array(grok.quotaWindows.reversed())] {
            let reordered = ProviderSnapshot(
                providerID: .grok, displayName: "Grok", authStatus: .authenticated,
                quotaWindows: windows, todayUsage: .unavailable, weekUsage: .unavailable
            )
            let (route, _) = suggestion([reordered, snapshot(.claudeCode, used: 40)])
            XCTAssertEqual(route.target, .grok)
            XCTAssertEqual(route.window, "Grok family pool")
            XCTAssertEqual(route.detail,
                           "67% left in its tightest window. Use this plan before unused capacity resets in 24 hours.")
        }
    }

    private func labelledGrokWindows(shortResetIn: TimeInterval) -> ProviderSnapshot {
        let short = snapshot(.grok, .fiveHour, used: 20, resetIn: shortResetIn, label: "Fast requests")
        let weekly = snapshot(.grok, used: 33, resetIn: 86_400, label: "Grok family pool")
        return ProviderSnapshot(
            providerID: .grok, displayName: "Grok", authStatus: .authenticated,
            quotaWindows: short.quotaWindows + weekly.quotaWindows,
            todayUsage: .unavailable, weekUsage: .unavailable
        )
    }

    func testRouteCardPreservesGrokFamilyPoolCapitals() {
        let now = Date(timeIntervalSince1970: 1_794_582_000)
        func window(_ type: QuotaWindowType, used: Double, resetIn: TimeInterval, label: String?) -> QuotaWindow {
            QuotaWindow(
                providerID: .grok, type: type, used: used, limit: 100, remaining: 100 - used,
                resetAt: now.addingTimeInterval(resetIn), confidence: .providerReported, source: "test",
                label: label, observedAt: now.addingTimeInterval(-60), windowDuration: 7 * 86_400
            )
        }
        let grok = ProviderSnapshot(
            providerID: .grok, displayName: "Grok", authStatus: .authenticated,
            quotaWindows: [
                window(.fiveHour, used: 20, resetIn: 41 * 60, label: nil),
                window(.weekly, used: 36, resetIn: 3 * 86_400, label: "Grok family pool")
            ], todayUsage: .unavailable, weekUsage: .unavailable
        )
        let other = snapshot(.claudeCode, used: 40)
        let snapshots = [grok, other]
        let plan = RoutePlan.make(snapshots: snapshots, now: now)
        let route = RouteSuggestion.make(plan, snapshots: snapshots, now: now)
        XCTAssertEqual(route.target, .grok)
        XCTAssertEqual(route.window, "Grok family pool")
        XCTAssertTrue(route.detail.contains("64% left in its Grok family pool window."), route.detail)
        XCTAssertTrue(route.spoken.contains("Grok family pool window"), route.spoken)
    }
}

extension RouteSuggestionTests {
    func testTwoAccountCopyUsesInstalledCurrentHelperAndSingleAccountStaysBare() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let windows = snapshot(.codex, used: 10).quotaWindows
        let accounts = (1...2).map {
            ProviderAccountUsage(id: "demo-\($0)", accountID: "stable-\($0)",
                selector: AccountSelector(env: ["CODEX_HOME": folder.path]), label: "Demo \($0)",
                quotaWindows: windows, todayUsage: .unavailable, quotaStatus: .eligible)
        }
        for count in [1, 2] {
            let provider = ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
                quotaWindows: windows, todayUsage: .unavailable, weekUsage: .unavailable,
                accounts: Array(accounts.prefix(count)))
            let snapshots = [provider, snapshot(.claudeCode, used: 70)]
            let plan = RoutePlan.make(snapshots: snapshots, now: now)
            let route = RouteSuggestion.make(plan, snapshots: snapshots, now: now, helperIsCurrent: true)
            XCTAssertEqual(route.copyCommand, count == 2 ? "tokei start --for codex" : "codex")
            let fallback = RouteSuggestion.make(plan, snapshots: snapshots, now: now, helperIsCurrent: false)
            XCTAssertEqual(fallback.copyCommand, "codex", "missing or old helper keeps the bare command")
            XCTAssertEqual(RouteCopy.copyCommand(for: "codex"), "codex", "start must never launch itself")
            if count == 2 {
                XCTAssertEqual(RouteCopy.copyCommand(for: .codex, snapshots: snapshots, now: now,
                    accountID: "stable-2", helperIsCurrent: true), "codex", "last call names a different account")
                XCTAssertEqual(RouteCopy.copyCommand(for: .codex, snapshots: snapshots, now: now,
                    accountID: "stable-1", helperIsCurrent: true), "tokei start --for codex")
            }
        }
    }

    func testHelperVersionMissingOldCurrentAndNewer() throws {
        XCTAssertFalse(RouteCopy.helperVersionIsCurrent(nil, appVersion: "1.2.3"))
        XCTAssertFalse(RouteCopy.helperVersionIsCurrent("1.2.2", appVersion: "1.2.3"))
        XCTAssertTrue(RouteCopy.helperVersionIsCurrent("1.2.3", appVersion: "1.2.3"))
        XCTAssertTrue(RouteCopy.helperVersionIsCurrent("1.2.10", appVersion: "1.2.3"))
        XCTAssertFalse(RouteCopy.helperVersionIsCurrent("garbage", appVersion: "1.2.3"))
        XCTAssertFalse(RouteCopy.helperVersionIsCurrent("1.2.3", appVersion: nil))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertFalse(RouteCopy.installedHelperIsCurrent(home: folder, path: folder.path, appVersion: "1.2.3"))
        let helper = Bundle(for: FrameCapture.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("tokei")
        let result = try ReviewCLIProbe.run(["version"])
        let version = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "tokei ", with: "")
        let path = helper.deletingLastPathComponent().path
        XCTAssertTrue(RouteCopy.installedHelperIsCurrent(home: folder, path: path,
                                                        appVersion: version))
        XCTAssertFalse(RouteCopy.installedHelperIsCurrent(home: folder, path: path,
                                                         appVersion: "9999.0.0"))
    }
}
