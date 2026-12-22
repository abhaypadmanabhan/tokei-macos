import XCTest
@testable import AIUsageDashboardCore

@MainActor
final class IdlePaidPlanTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return value
    }

    private func day(_ offset: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 3, day: 10 + offset, hour: 12))!
    }

    private func snapshot(_ id: ProviderID, days: [Int], windows: [QuotaWindow] = []) -> ProviderSnapshot {
        ProviderSnapshot(providerID: id, displayName: id == .gemini ? "Gemini" : id.rawValue,
                         authStatus: .authenticated, quotaWindows: windows,
                         todayUsage: .unavailable, weekUsage: .unavailable,
                         dailyTotals: Dictionary(uniqueKeysWithValues: days.map { (day($0), 100) }))
    }

    private func model(_ snapshots: [ProviderSnapshot], costs: [ProviderID: Double]) -> DashboardViewModel {
        let suite = "IdlePaidPlanTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = MaxxerPlanCostStore(defaults: defaults)
        for (id, cost) in costs { store.setMonthlyUSD(cost, for: id.rawValue) }
        let now = day(0)
        let model = DashboardViewModel(calendar: calendar, now: { now }, burnDefaults: defaults)
        model.snapshots = snapshots
        return model
    }

    func testMissingPricesOnlyForVisiblePlansAndDisappearAfterSave() {
        let plan = ProviderSnapshot(providerID: .gemini, displayName: "Gemini",
            authStatus: .authenticated,
            quotaWindows: [QuotaWindow(providerID: .gemini, type: .daily, used: 10, limit: 100,
                confidence: .exact, source: "test plan")],
            todayUsage: .unavailable, weekUsage: .unavailable)
        let model = model([plan, snapshot(.codex, days: [0])], costs: [:])
        XCTAssertEqual(model.overviewUnpricedPlans.map(\.providerID), [.gemini])
        XCTAssertEqual(model.overviewUnpricedPlans.first?.text,
                       "Add what you pay for Gemini to see when it goes to waste")
        model.burnDefaults.set(true, forKey: "provider_hidden_gemini")
        XCTAssertTrue(model.overviewUnpricedPlans.isEmpty)
        model.burnDefaults.set(false, forKey: "provider_hidden_gemini")
        MaxxerPlanCostStore(defaults: model.burnDefaults).setMonthlyUSD(20, for: "gemini")
        XCTAssertTrue(model.overviewUnpricedPlans.isEmpty)
    }

    func testMissingPricePromptsCapAtTwoHighestUsagePlans() {
        let plans = [ProviderID.gemini, .codex, .cursor].enumerated().map { index, id in
            ProviderSnapshot(providerID: id, displayName: id.rawValue, authStatus: .authenticated,
                quotaWindows: [QuotaWindow(providerID: id, type: .daily, used: 10, limit: 100,
                    confidence: .exact, source: "test plan")],
                todayUsage: .unavailable, weekUsage: .unavailable,
                dailyTotals: [day(0): (index + 1) * 100])
        }
        let model = model(plans, costs: [:])
        XCTAssertEqual(model.overviewUnpricedPlans.map(\.providerID), [.cursor, .codex])
        model.snapshots.reverse()
        XCTAssertEqual(model.overviewUnpricedPlans.map(\.providerID), [.cursor, .codex])
    }

    func testSixIdleDaysShowsPaidPlanRegardlessOfChartRange() throws {
        let model = model([snapshot(.gemini, days: [-6])], costs: [.gemini: 20])
        for range in [UsageRange.today, .sevenDay, .thirtyDay, .ninetyDay] {
            model.range = range
            let line = try XCTUnwrap(model.overviewIdlePaidPlans.first)
            XCTAssertEqual(line.providerID, .gemini)
            XCTAssertEqual(line.idleDays, 6)
            XCTAssertEqual(line.text, "Gemini: paid $20/month, not used in 6 days")
        }
    }

    private func window(used: Double? = 47, reset: Date?, duration: TimeInterval?) -> QuotaWindow {
        QuotaWindow(providerID: .gemini, type: .daily, used: used, resetAt: reset,
                    confidence: .providerReported, source: "test", windowDuration: duration)
    }

    func testLiveQuotaUseAfterLastLocalUseHidesIdlePlan() {
        let live = window(reset: day(1), duration: 86_400)
        let zero = window(used: 0, reset: day(1), duration: 86_400)
        // Any current used window is enough, even when another window is empty.
        let model = model([snapshot(.gemini, days: [-6], windows: [zero, live])], costs: [.gemini: 20])
        XCTAssertTrue(model.overviewIdlePaidPlans.isEmpty)
    }

    func testWindowOpenedAtNoonOnLastUseDayKeepsIdlePlan() {
        let start = day(-6)
        let live = window(reset: start.addingTimeInterval(7 * 86_400), duration: 7 * 86_400)
        let model = model([snapshot(.gemini, days: [-6], windows: [live])], costs: [.gemini: 20])
        XCTAssertEqual(model.overviewIdlePaidPlans.map(\.idleDays), [6])
    }

    func testWindowOpenedAtNextLocalMidnightHidesIdlePlan() throws {
        let start = try XCTUnwrap(calendar.date(byAdding: .day, value: 1,
                                              to: calendar.startOfDay(for: day(-6))))
        let live = window(reset: start.addingTimeInterval(7 * 86_400), duration: 7 * 86_400)
        let model = model([snapshot(.gemini, days: [-6], windows: [live])], costs: [.gemini: 20])
        XCTAssertTrue(model.overviewIdlePaidPlans.isEmpty)
    }

    func testQuotaWithoutEvidenceOfNewUseKeepsIdlePlan() {
        let lastUseDay = calendar.startOfDay(for: day(-6))
        let cases: [[QuotaWindow]] = [
            [],
            [window(used: 0, reset: day(1), duration: 86_400)],
            [window(reset: day(1), duration: 8 * 86_400)], // Opened before local use.
            [window(reset: lastUseDay.addingTimeInterval(7 * 86_400), duration: 7 * 86_400)],
            [window(reset: day(0), duration: 86_400)], // Already reset, including exactly now.
            [window(reset: day(-1), duration: 86_400)],
            [window(reset: nil, duration: 86_400)],
            [window(reset: day(1), duration: nil)],
            [window(used: nil, reset: day(1), duration: 86_400)],
            [window(reset: day(1), duration: 0)],
            [window(reset: day(2), duration: 86_400)] // Has not opened yet.
        ]
        for (index, windows) in cases.enumerated() {
            let model = model([snapshot(.gemini, days: [-6], windows: windows)], costs: [.gemini: 20])
            XCTAssertEqual(model.overviewIdlePaidPlans.map(\.idleDays), [6], "case \(index)")
        }
    }

    func testRecentUseAndMissingCostStayOut() {
        let model = model([snapshot(.gemini, days: [-4]), snapshot(.codex, days: [-6])],
                          costs: [.gemini: 20])
        XCTAssertTrue(model.overviewIdlePaidPlans.isEmpty)
        model.snapshots = [snapshot(.gemini, days: [-6, 0])]
        XCTAssertTrue(model.overviewIdlePaidPlans.isEmpty)
    }

    func testFiveDayBoundaryAcrossDaylightSavingAndNoInventedAge() {
        let model = model([snapshot(.gemini, days: [-5]), snapshot(.codex, days: [])],
                          costs: [.gemini: 20, .codex: 100])
        XCTAssertEqual(model.overviewIdlePaidPlans.map(\.idleDays), [5])
        model.snapshots = [snapshot(.gemini, days: [1])]
        XCTAssertTrue(model.overviewIdlePaidPlans.isEmpty)
    }

    func testHighestCostsFirstWithAtMostTwoAndStableTies() {
        let model = model([snapshot(.gemini, days: [-6]), snapshot(.codex, days: [-8]),
                           snapshot(.cursor, days: [-9])],
                          costs: [.gemini: 20, .codex: 100, .cursor: 30])
        XCTAssertEqual(model.overviewIdlePaidPlans.map(\.providerID), [.codex, .cursor])
        MaxxerPlanCostStore(defaults: model.burnDefaults).setMonthlyUSD(100, for: "cursor")
        model.snapshots.reverse()
        XCTAssertEqual(model.overviewIdlePaidPlans.map(\.providerID), [.codex, .cursor])
    }

    func testHiddenAndZeroCostProvidersStayOut() {
        let model = model([snapshot(.gemini, days: [-6]), snapshot(.codex, days: [-8])],
                          costs: [.gemini: 20, .codex: 0])
        model.burnDefaults.set(true, forKey: "provider_hidden_gemini")
        XCTAssertTrue(model.overviewIdlePaidPlans.isEmpty)
    }
}
