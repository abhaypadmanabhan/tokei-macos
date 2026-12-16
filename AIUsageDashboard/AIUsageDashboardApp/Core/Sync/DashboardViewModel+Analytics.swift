import Foundation

/// Read-only analytics projections, kept apart from refresh and preference state.
extension DashboardViewModel {
    public func rangedCacheReads(for providerID: ProviderID) -> Int {
        let reference = now()
        let days = snapshot(for: providerID)?.cacheReadDays(now: reference, calendar: analyticsCalendar) ?? [:]
        return UsageAnalytics.total(dailyTotals: days, range: range, calendar: analyticsCalendar, now: reference)
    }

    // MARK: - Visual redesign analytics surface

    public var overviewTrend: [(date: Date, tokens: Int)] {
        UsageAnalytics.trend(
            dailyTotals: overviewDailyTotals,
            range: range,
            calendar: analyticsCalendar,
            now: now()
        )
    }

    public var providerSplit: [(provider: ProviderID, tokens: Int)] {
        UsageAnalytics.providerSplit(
            snapshots: snapshots,
            range: range,
            calendar: analyticsCalendar,
            now: now(),
            hiddenProviders: hiddenProviders
        )
    }

    /// Tokens in the selected range. D12: `overviewDelta` belongs beside this, never beside today.
    public var overviewRangedTotal: Int {
        UsageAnalytics.total(
            dailyTotals: overviewDailyTotals,
            range: range,
            calendar: analyticsCalendar,
            now: now()
        )
    }

    /// Like for like: the last N complete days against the N before them. Today's part-day is
    /// in neither side (a part-day set against a full day always reads as a drop); `nil` for
    /// lifetime and custom ranges, or when any agent counted in those days is recorded only
    /// from partway through the earlier period (`UsageAnalytics.historiesCover`).
    public var overviewDelta: Double? {
        guard let days = UsageAnalytics.dayCount(for: range),
              let yesterday = analyticsCalendar.date(byAdding: .day, value: -1,
                                                     to: analyticsCalendar.startOfDay(for: now()))
        else { return nil }
        let totals = overviewDailyTotals
        let histories = visibleSnapshots.map { snapshot in
            Set(UsageAnalytics.normalizedDailyTotals(snapshot.dailyTotals ?? [:], calendar: analyticsCalendar)
                .filter { $0.value > 0 }.keys)
        }
        let previousBounds = UsageAnalytics.dayBounds(
            .previousDays(days), calendar: analyticsCalendar, today: yesterday
        )
        guard let previousStart = previousBounds.start,
              UsageAnalytics.historiesCover(histories, from: previousStart, to: yesterday) else { return nil }
        let previous = UsageAnalytics.filteredDailyTotals(
            totals, range: .previousDays(days), calendar: analyticsCalendar, now: yesterday
        )
        guard !previous.isEmpty else { return nil }
        let current = UsageAnalytics.filteredDailyTotals(
            totals, range: .days(days), calendar: analyticsCalendar, now: yesterday
        )
        return UsageAnalytics.delta(current: current.values.reduce(0, +), previous: previous.values.reduce(0, +))
    }

    /// Overview › Cost for the visible providers, priced with the Value tab's table.
    public var overviewCost: CostSummary {
        UsageAnalytics.costSummary(
            snapshots: visibleSnapshots, range: range,
            pricing: PricingEngine(table: PricingService.cachedTable()), calendar: analyticsCalendar, now: now()
        )
    }

    public var streak: (current: Int, longest: Int) {
        UsageAnalytics.streak(dailyTotals: rangedOverviewDailyTotals, calendar: analyticsCalendar, now: now())
    }

    public var bestDay: (date: Date, tokens: Int)? {
        UsageAnalytics.bestDay(dailyTotals: rangedOverviewDailyTotals)
    }

    public var leastActiveDay: (date: Date, tokens: Int)? {
        UsageAnalytics.leastActiveDay(dailyTotals: rangedOverviewDailyTotals)
    }

    public var dailyAverage: Int? {
        UsageAnalytics.dailyAverage(dailyTotals: rangedOverviewDailyTotals)
    }

    public func trend(for id: ProviderID) -> [(date: Date, tokens: Int)] {
        guard let dailyTotals = snapshot(for: id)?.dailyTotals else { return [] }
        return UsageAnalytics.trend(dailyTotals: dailyTotals, range: range, calendar: analyticsCalendar, now: now())
    }

    public func heatmap(for id: ProviderID) -> [[Int?]]? {
        guard let hourlyTotals = snapshot(for: id)?.hourlyTotals else { return nil }
        return UsageAnalytics.heatmapMatrix(
            hourlyTotals: hourlyTotals,
            range: range,
            calendar: analyticsCalendar,
            now: now()
        )
    }

    public func peakHour(for id: ProviderID) -> (hour: Int, tokens: Int)? {
        guard let hourlyTotals = snapshot(for: id)?.hourlyTotals else { return nil }
        return UsageAnalytics.peakHour(hourlyTotals: hourlyTotals, calendar: analyticsCalendar)
    }

    private var overviewDailyTotals: [Date: Int] {
        UsageAnalytics.aggregateDailyTotals(
            snapshots: snapshots,
            hiddenProviders: hiddenProviders,
            calendar: analyticsCalendar
        )
    }

    private var rangedOverviewDailyTotals: [Date: Int] {
        UsageAnalytics.filteredDailyTotals(
            overviewDailyTotals,
            range: UsageAnalytics.dailyRange(for: range),
            calendar: analyticsCalendar,
            now: now()
        )
    }
}
