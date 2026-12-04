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
            _ = model.isLoading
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

    // MARK: VoiceOver sentence (#97)

    private func reading(
        provider: String = "Claude Code", account: String? = nil, used: Double,
        window: QuotaWindowType = .weekly, label: String? = nil
    ) -> AccountPressureReading {
        AccountPressureReading(
            providerID: .claudeCode, providerName: provider, accountID: "a", accountLabel: account ?? provider,
            usedPercent: used, window: window, windowLabel: label, resetAt: nil
        )
    }

    func testStatusItemIsSpokenAsAWholeSentenceNotABareNumber() {
        XCTAssertEqual(
            MenuBarLabelModel.spokenLabel(for: reading(used: 71.4)),
            "Tokei, 71% of Claude Code weekly window used"
        )
        XCTAssertEqual(
            MenuBarLabelModel.spokenLabel(for: reading(used: 40, window: .fiveHour)),
            "Tokei, 40% of Claude Code 5-hour window used"
        )
    }

    func testSpokenLabelNamesTheAccountAndTheProvidersOwnWindowLabel() {
        XCTAssertEqual(
            MenuBarLabelModel.spokenLabel(for: reading(account: "account-1", used: 88)),
            "Tokei, 88% of Claude Code account-1 weekly window used"
        )
        XCTAssertEqual(
            MenuBarLabelModel.spokenLabel(
                for: reading(provider: "Antigravity", used: 12, label: "Claude and GPT Models")
            ),
            "Tokei, 12% of Antigravity Claude and GPT Models window used"
        )
    }

    func testNoReadingIsSaidNotSpokenAsZero() {
        XCTAssertEqual(MenuBarLabelModel.spokenLabel(for: nil), "Tokei, no live quota reading yet")
        let model = MenuBarLabelModel(viewModel: DashboardViewModel())
        XCTAssertTrue(model.spokenLabel.hasPrefix("Tokei, no live quota reading yet"), model.spokenLabel)
    }

    func testSpokenLabelKeepsTheNumberTheItemShows() {
        XCTAssertEqual(
            MenuBarLabelModel.spokenMetric(.todayTokens, today: 1_234_567, todayIsUnknown: false, lifetime: nil),
            "1.23M tokens today"
        )
        XCTAssertEqual(
            MenuBarLabelModel.spokenMetric(.todayTokens, today: 0, todayIsUnknown: true, lifetime: nil),
            "today's tokens not known yet"
        )
        XCTAssertEqual(
            MenuBarLabelModel.spokenMetric(.lifetime, today: 0, todayIsUnknown: false, lifetime: 2_500_000_000),
            "2.50B tokens all time"
        )
        XCTAssertNil(MenuBarLabelModel.spokenMetric(.tightestPercent, today: 5, todayIsUnknown: false, lifetime: nil))
        XCTAssertNil(MenuBarLabelModel.spokenMetric(.iconOnly, today: 5, todayIsUnknown: false, lifetime: nil))
    }

    func testModelSentenceAppendsTheShownMetric() {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: MenuBarDisplayMode.storageKey)
        defer { defaults.set(saved, forKey: MenuBarDisplayMode.storageKey) }
        defaults.set(MenuBarDisplayMode.todayTokens.rawValue, forKey: MenuBarDisplayMode.storageKey)
        let model = MenuBarLabelModel(viewModel: DashboardViewModel())
        let metric = MenuBarLabelModel.spokenMetric(
            .todayTokens, today: model.todayTotal, todayIsUnknown: model.todayIsUnknown, lifetime: nil
        )
        XCTAssertEqual(model.spokenLabel, "Tokei, no live quota reading yet, \(metric ?? "")")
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
