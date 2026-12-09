import XCTest
@testable import AIUsageDashboardCore

final class PopoverFreshnessTests: XCTestCase {
    @MainActor
    func testPeriodicRefreshHandoffDoesNotFlashStaleButMissedRefreshDoes() {
        let reading = Date(timeIntervalSince1970: 1_793_178_000)
        let model = DashboardViewModel()
        model.lastSyncedAt = reading
        func present(_ seconds: TimeInterval) -> PopoverFreshness {
            PopoverFreshness(viewModel: model, now: reading.addingTimeInterval(seconds), lowPower: false,
                refreshingAfterUpdate: false, completedAt: nil)
        }
        for seconds in [299.0, 300, 300.1, 305, 315] {
            XCTAssertFalse(present(seconds).isStale, "Periodic handoff at \(seconds)s")
            XCTAssertNil(present(seconds).line, "Periodic handoff must not insert an age row")
        }
        XCTAssertTrue(present(315.1).isStale, "Tolerance must not hide a missed refresh")
        XCTAssertEqual(present(315.1).line, "Updated 5 min ago")
        model.lastSyncedAt = reading.addingTimeInterval(310)
        XCTAssertFalse(present(315.1).isStale)
        XCTAssertNil(present(315.1).line, "A silent replacement does not announce completion")
    }

    @MainActor
    func testLowPowerModeAgeAndDimmingUseTheSameWindow() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        let model = DashboardViewModel()
        func present(age: TimeInterval, lowPower: Bool) -> PopoverFreshness {
            model.lastSyncedAt = now.addingTimeInterval(-age)
            return PopoverFreshness(viewModel: model, now: now, lowPower: lowPower,
                refreshingAfterUpdate: false, completedAt: nil)
        }
        for age in [301.0, 720, 1800, 1815] {
            XCTAssertFalse(present(age: age, lowPower: true).isStale)
            XCTAssertNil(present(age: age, lowPower: true).line,
                "Low Power Mode must not show stale age beside a fresh hero")
        }
        XCTAssertTrue(present(age: 1815.1, lowPower: true).isStale)
        XCTAssertEqual(present(age: 1815.1, lowPower: true).line, "Updated 30 min ago")
        XCTAssertTrue(present(age: 720, lowPower: false).isStale)
        XCTAssertEqual(present(age: 720, lowPower: false).line, "Updated 12 min ago")
    }

    @MainActor
    func testPopoverPresentationReadsLiveModelAcrossSilentAndVisibleRefreshes() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        let model = DashboardViewModel()
        func present(upgrade: Bool = false, completedAt: Date? = nil) -> PopoverFreshness {
            PopoverFreshness(viewModel: model, now: now, lowPower: false,
                refreshingAfterUpdate: upgrade, completedAt: completedAt)
        }
        XCTAssertTrue(present().isStale)
        XCTAssertEqual(present().line, "Not updated yet")
        model.lastSyncedAt = now.addingTimeInterval(-720)
        XCTAssertTrue(present().isStale)
        XCTAssertEqual(present().line, "Updated 12 min ago")
        // Same presented model; a background update has no visible progress/completion.
        model.lastSyncedAt = now
        XCTAssertFalse(present().isStale)
        XCTAssertNil(present().line)
        model.isLoading = true
        XCTAssertEqual(present().line, "Updating…")
        XCTAssertEqual(present(upgrade: true).line, "Refreshing after update…")
        model.isLoading = false
        XCTAssertEqual(present(completedAt: now).line, "Updated just now")
        XCTAssertNil(present().line, "Reopening cannot reuse another presentation's completion")
    }

    @MainActor
    func testPresentationUsesLiveVisibleProviderReadingsInsteadOfGlobalSyncTime() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        let defaults = UserDefaults.standard
        let before = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        var arguments = before
        arguments[ProviderVisibility.key(for: .codex)] = false
        arguments[ProviderVisibility.key(for: .claudeCode)] = true
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let model = DashboardViewModel()
        model.lastSyncedAt = now
        func reading(_ id: ProviderID, age: TimeInterval) -> ProviderSnapshot {
            ProviderSnapshot(providerID: id, displayName: id.rawValue, authStatus: .authenticated,
                todayUsage: .unavailable, weekUsage: .unavailable, lastSyncedAt: now.addingTimeInterval(-age))
        }
        func present() -> PopoverFreshness {
            PopoverFreshness(viewModel: model, now: now, lowPower: false,
                refreshingAfterUpdate: false, completedAt: nil)
        }
        model.snapshots = [reading(.codex, age: 720), reading(.claudeCode, age: 3600)]
        XCTAssertTrue(present().isStale)
        XCTAssertEqual(present().line, "Updated 12 min ago", "A hidden provider must not age the hero")
        // Only the provider's reading changes; the global completion time stays the same.
        model.snapshots = [reading(.codex, age: 0), reading(.claudeCode, age: 3600)]
        XCTAssertFalse(present().isStale)
        XCTAssertNil(present().line)
    }
}
