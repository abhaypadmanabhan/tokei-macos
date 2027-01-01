import Observation
import XCTest
@testable import AIUsageDashboardCore

/// WP-C AC 6: the status-item label redraws only when what it shows changes. Each label render
/// makes `NSStatusItem` redraw its replicant snapshot, which a Time Profiler pass found to be the
/// largest block inside tab-switch stalls when the label observed the whole view model.
@MainActor
final class MenuBarLabelModelTests: XCTestCase {
    private func settle() {
        let turn = expectation(description: "main queue turn")
        DispatchQueue.main.async { turn.fulfill() }
        wait(for: [turn], timeout: 2)
    }

    /// True once any label value the view reads is written.
    private func observe(_ model: MenuBarLabelModel) -> () -> Bool {
        final class Flag: @unchecked Sendable { var fired = false }
        let flag = Flag()
        withObservationTracking {
            _ = model.todayTotal
            _ = model.todayIsUnknown
            _ = model.tightestPercent
            _ = model.lifetimeTokens
            _ = model.hasWaste
            _ = model.isLoading
            _ = model.spokenLabel
        } onChange: {
            flag.fired = true
        }
        return { flag.fired }
    }

    func testAWriteTheLabelDoesNotShowLeavesItAlone() {
        let viewModel = DashboardViewModel()
        let model = MenuBarLabelModel(viewModel: viewModel)
        let fired = observe(model)
        viewModel.showingSettings = true   // what every tab switch used to send
        viewModel.showingSettings = false
        viewModel.range = .thirtyDay
        settle()
        XCTAssertFalse(fired(), "a write that changes nothing on the label must not redraw the status item")
    }

    func testTodaysTokensReachTheLabel() {
        for id in ProviderID.allCases { ProviderVisibility.setHidden(false, for: id) }
        let viewModel = DashboardViewModel()
        let model = MenuBarLabelModel(viewModel: viewModel)
        let fired = observe(model)
        viewModel.snapshots = [ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
            todayUsage: TokenUsage(inputTokens: 1_200_000, outputTokens: 300_000, confidence: .exact),
            weekUsage: .unavailable
        )]
        settle()
        XCTAssertTrue(fired())
        XCTAssertEqual(model.todayTotal, 1_500_000)
    }

    func testStatusSentenceNamesTheProviderWindowAndKeepsAccountPrivate() {
        let reading = AccountPressureReading(
            providerID: .claudeCode, providerName: "Claude Code", accountID: "private-account-id",
            accountLabel: "private@example.invalid", usedPercent: 71.4, window: .weekly,
            windowLabel: nil, resetAt: nil
        )
        XCTAssertEqual(MenuBarLabelModel.spokenLabel(for: reading), "Tokei, 71% of Claude Code weekly window used")
        XCTAssertEqual(MenuBarLabelModel.spokenLabel(for: nil), "Tokei, no live quota reading yet")
    }

    func testStatusSentenceIgnoresLocalTokensAndDisplayMode() {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: MenuBarDisplayMode.storageKey)
        defer { defaults.set(saved, forKey: MenuBarDisplayMode.storageKey) }
        let viewModel = DashboardViewModel()
        let model = MenuBarLabelModel(viewModel: viewModel)
        for mode in MenuBarDisplayMode.allCases {
            defaults.set(mode.rawValue, forKey: MenuBarDisplayMode.storageKey)
            viewModel.snapshots = [ProviderSnapshot(
                providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
                todayUsage: TokenUsage(inputTokens: 1_234_567, outputTokens: 456, confidence: .exact),
                weekUsage: .unavailable
            )]
            model.refresh()
            XCTAssertEqual(model.spokenLabel, "Tokei, no live quota reading yet")
        }
    }

    func testFreshStatusSentenceIncludesResetTime() {
        let reading = AccountPressureReading(
            providerID: .claudeCode, providerName: "Claude Code", accountID: "private-account-id",
            accountLabel: "private@example.invalid", usedPercent: 42, window: .fiveHour,
            windowLabel: nil, resetAt: Date().addingTimeInterval(7200)
        )
        XCTAssertEqual(MenuBarLabelModel.spokenLabel(for: reading),
            "Tokei, 42% of Claude Code 5-hour window used, resets in 2 hours")
    }

    func testStaleStatusSentenceDropsNumberAndRecoversAfterSilentSync() {
        let now = Date()
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: ProviderVisibility.key(for: .claudeCode))
        defer { defaults.set(saved, forKey: ProviderVisibility.key(for: .claudeCode)) }
        ProviderVisibility.setHidden(false, for: .claudeCode)
        let viewModel = DashboardViewModel(now: { now })
        let window = QuotaWindow(providerID: .claudeCode, type: .fiveHour, used: 42, limit: 100,
            resetAt: now.addingTimeInterval(7200), confidence: .providerReported, source: "test")
        func snapshot(age: TimeInterval) -> ProviderSnapshot {
            ProviderSnapshot(providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
                quotaWindows: [window], todayUsage: .unavailable, weekUsage: .unavailable,
                lastSyncedAt: now.addingTimeInterval(-age))
        }
        // A healthy global completion must not make an older provider reading current.
        viewModel.lastSyncedAt = now
        viewModel.snapshots = [snapshot(age: 3600)]
        let model = MenuBarLabelModel(viewModel: viewModel)
        XCTAssertEqual(model.spokenLabel, "Tokei, no current reading")
        viewModel.snapshots = [snapshot(age: 0)]
        settle()
        XCTAssertEqual(model.spokenLabel,
            "Tokei, 42% of Claude Code 5-hour window used, resets in 2 hours")
    }

    func testClockTickAgesTheSentenceWithoutAnotherSync() {
        let now = Date()
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: ProviderVisibility.key(for: .claudeCode))
        defer { defaults.set(saved, forKey: ProviderVisibility.key(for: .claudeCode)) }
        ProviderVisibility.setHidden(false, for: .claudeCode)
        let viewModel = DashboardViewModel(now: { now })
        let window = QuotaWindow(providerID: .claudeCode, type: .fiveHour, used: 42, limit: 100,
            resetAt: now.addingTimeInterval(7200), confidence: .providerReported, source: "test")
        viewModel.snapshots = [ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
            quotaWindows: [window], todayUsage: .unavailable, weekUsage: .unavailable, lastSyncedAt: now
        )]
        let model = MenuBarLabelModel(viewModel: viewModel)
        model.refresh(now: now)
        XCTAssertEqual(model.spokenLabel,
            "Tokei, 42% of Claude Code 5-hour window used, resets in 2 hours")
        let fired = observe(model)
        model.refresh(now: now)
        XCTAssertFalse(fired(), "an unchanged clock tick must not redraw the status item")
        model.refresh(now: now.addingTimeInterval(3600))
        XCTAssertEqual(model.spokenLabel, "Tokei, no current reading")
    }

    func testLoadingFlagDrivesTheSpinner() {
        let viewModel = DashboardViewModel()
        let model = MenuBarLabelModel(viewModel: viewModel)
        viewModel.isLoading = true
        settle()
        XCTAssertTrue(model.isLoading)
        viewModel.isLoading = false
        settle()
        XCTAssertFalse(model.isLoading)
    }
}

extension MenuBarLabelModelTests {
    private func assertClear(_ model: MenuBarLabelModel, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(model.spokenLabel.contains("a paid plan is going to waste today"), file: file, line: line)
        XCTAssertFalse(model.hasWaste, file: file, line: line)
    }

    private func isolateRoutingPreferences() -> [String: Any] {
        let defaults = UserDefaults.standard
        let previous = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var arguments = previous
        arguments[RoutingPreferences.excludedProvidersKey] = [String]()
        arguments[RoutingPreferences.skippedProvidersKey] = [String: Double]()
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        return previous
    }

    func testWasteSentenceTracksFreshCapacityAndPreferences() {
        let defaults = UserDefaults.standard
        let previous = isolateRoutingPreferences()
        defer { defaults.setVolatileDomain(previous, forName: UserDefaults.argumentDomain) }
        let keys = [MorningBriefing.enabledKey, ProviderVisibility.key(for: .codex)]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        defaults.set(true, forKey: MorningBriefing.enabledKey)
        ProviderVisibility.setHidden(false, for: .codex)
        let now = Date()
        let viewModel = DashboardViewModel(now: { now })
        let model = MenuBarLabelModel(viewModel: viewModel)
        func refresh(used: Double = 36, age: TimeInterval = 0, reset: TimeInterval = 3600) {
            let window = QuotaWindow(providerID: .codex, type: .weekly, used: used, limit: 100,
                resetAt: now.addingTimeInterval(reset), confidence: .providerReported,
                source: "fixture", observedAt: now.addingTimeInterval(-age))
            viewModel.snapshots = [ProviderSnapshot(providerID: .codex, displayName: "Codex",
                authStatus: .authenticated, quotaWindows: [window], todayUsage: .unavailable,
                weekUsage: .unavailable, lastSyncedAt: now)]
            model.refresh(now: now)
        }
        let phrase = "a paid plan is going to waste today"
        refresh()
        XCTAssertTrue(model.spokenLabel.hasSuffix(phrase))
        XCTAssertTrue(model.hasWaste)
        ProviderVisibility.setHidden(true, for: .codex)
        refresh()
        XCTAssertFalse(model.hasWaste)
        ProviderVisibility.setHidden(false, for: .codex)
        refresh(used: 90)
        assertClear(model)
        refresh(age: 1800)
        assertClear(model)
        refresh(reset: 0)
        assertClear(model)
        defaults.set(false, forKey: MorningBriefing.enabledKey)
        refresh()
        assertClear(model)
        defaults.set(true, forKey: MorningBriefing.enabledKey)
        viewModel.setSuggestInRouting(false, for: .codex)
        refresh()
        assertClear(model)
        viewModel.setSuggestInRouting(true, for: .codex)
        refresh()
        XCTAssertTrue(model.spokenLabel.hasSuffix(phrase))
        XCTAssertTrue(model.hasWaste)
        model.refresh(now: now.addingTimeInterval(1800))
        assertClear(model)
    }
}
