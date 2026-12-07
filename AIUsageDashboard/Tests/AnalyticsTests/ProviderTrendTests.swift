import XCTest
@testable import AIUsageDashboardCore

@MainActor
final class ProviderTrendTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return value
    }

    private func day(_ offset: Int, hour: Int = 0) -> Date {
        // Includes the March daylight-saving boundary; buckets are calendar days, not 86,400 seconds.
        calendar.date(from: DateComponents(year: 2026, month: 3, day: 15 + offset, hour: hour))!
    }

    private func snapshot(_ id: ProviderID, _ daily: [Date: Int]) -> ProviderSnapshot {
        ProviderSnapshot(providerID: id, displayName: id.rawValue, authStatus: .authenticated,
                         todayUsage: .unavailable, weekUsage: .unavailable, dailyTotals: daily)
    }

    private func model(_ snapshots: [ProviderSnapshot]) -> DashboardViewModel {
        let defaults = UserDefaults(suiteName: "ProviderTrendTests-\(UUID().uuidString)")!
        let now = day(0, hour: 12)
        let value = DashboardViewModel(calendar: calendar, now: { now }, burnDefaults: defaults)
        value.snapshots = snapshots
        return value
    }

    func testCalloutStaysOnTheHalfAwayFromTheDetailDay() throws {
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 7)))
        let days: [ProviderUsageDay] = try (-29...0).map { offset in
            ProviderUsageDay(date: try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: today)),
                             providers: [])
        }
        let december5 = try XCTUnwrap(days.first {
            calendar.component(.day, from: $0.date) == 5
        })

        XCTAssertTrue(try XCTUnwrap(days.last).prefersLeadingCallout(in: days), "Today stays visible")
        XCTAssertTrue(december5.prefersLeadingCallout(in: days), "Dec 5 stays visible in 30D")
        XCTAssertFalse(try XCTUnwrap(days.first).prefersLeadingCallout(in: days))
        XCTAssertFalse(days[14].prefersLeadingCallout(in: days))
        XCTAssertTrue(days[15].prefersLeadingCallout(in: days))
    }

    func testDailyStackPreservesEveryProvidersValueAndTotal() throws {
        let viewModel = model([
            snapshot(.claudeCode, [day(-1): 400, day(0): 200]),
            snapshot(.codex, [day(-1): 300, day(0): 0]),
            snapshot(.grok, [day(-1): 100, day(0): 50]),
            snapshot(.gemini, [day(0): 0])
        ])
        let days = viewModel.overviewProviderTrend
        XCTAssertEqual(days.map(\.tokens), [800, 250])
        let busy = try XCTUnwrap(days.first)
        XCTAssertEqual(busy.providers.map(\.provider), [.claudeCode, .codex, .grok])
        XCTAssertEqual(busy.providers.map(\.tokens), [400, 300, 100])
        XCTAssertEqual(days.last?.providers.map(\.provider), [.claudeCode, .grok])
        for (stack, total) in zip(days, viewModel.overviewTrend) {
            XCTAssertEqual(stack.date, total.date)
            XCTAssertEqual(stack.providers.reduce(0) { $0 + $1.tokens }, total.tokens)
        }
    }

    func testAllProvidersAreIncludedAndSameDayReadingsAreCombined() throws {
        let viewModel = model(ProviderID.allCases.map { snapshot($0, [day(0): 10]) } + [
            snapshot(.codex, [day(0, hour: 8): 5, day(0, hour: 16): 7])
        ])
        let today = try XCTUnwrap(viewModel.overviewProviderTrend.first)
        XCTAssertEqual(today.providers.map(\.provider), ProviderID.allCases)
        XCTAssertEqual(today.providers.first { $0.provider == .codex }?.tokens, 22)
        XCTAssertEqual(today.tokens, 102)
        XCTAssertEqual(viewModel.overviewTrend.first?.tokens, 102)
    }

    func testSevenThirtyAndNinetyDayWindowsKeepExactBoundary() {
        let viewModel = model([
            snapshot(.claudeCode, [day(-90): 1, day(-89): 2, day(-30): 4, day(-29): 8,
                                   day(-7): 16, day(-6): 32, day(0): 64, day(1): 128]),
            snapshot(.grok, [day(-89): 3, day(-29): 9, day(-6): 33, day(0): 65])
        ])
        for (range, count, first, total) in [
            (UsageRange.sevenDay, 7, -6, 194),
            (.thirtyDay, 30, -29, 227),
            (.ninetyDay, 90, -89, 236)
        ] {
            viewModel.range = range
            let days = viewModel.overviewProviderTrend
            XCTAssertEqual(days.count, count)
            XCTAssertEqual(days.first?.date, day(first))
            XCTAssertEqual(days.last?.date, day(0))
            XCTAssertEqual(days.reduce(0) { $0 + $1.tokens }, total)
            XCTAssertEqual(days.map(\.tokens), viewModel.overviewTrend.map(\.tokens))
        }
    }

    func testMissingDayHasZeroTotalAndNoTooltipProviders() {
        let viewModel = model([snapshot(.claudeCode, [day(-2): 10, day(0): 20]),
                        snapshot(.grok, [day(-1): 0])])
        XCTAssertEqual(viewModel.overviewProviderTrend.map(\.tokens), [10, 0, 20])
        XCTAssertEqual(viewModel.overviewProviderTrend[1].providers.count, 0)
    }

    func testHiddenProvidersAndEmptyHistoryStayOut() {
        let defaults = UserDefaults(suiteName: "ProviderTrendTests-\(UUID().uuidString)")!
        defaults.set(true, forKey: "provider_hidden_codex")
        let now = day(0)
        let viewModel = DashboardViewModel(calendar: calendar, now: { now }, burnDefaults: defaults)
        viewModel.snapshots = [snapshot(.claudeCode, [day(0): 10]), snapshot(.codex, [day(-1): 100])]
        XCTAssertEqual(viewModel.overviewProviderTrend.map(\.tokens), [10])
        XCTAssertEqual(viewModel.overviewProviderTrend.first?.providers.map(\.provider), [.claudeCode])
        viewModel.snapshots = [snapshot(.grok, [day(0): 0])]
        XCTAssertTrue(viewModel.overviewProviderTrend.isEmpty)
        viewModel.snapshots = []
        XCTAssertTrue(viewModel.overviewProviderTrend.isEmpty)
    }
}
