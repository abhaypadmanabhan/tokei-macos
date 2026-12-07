import Foundation

/// One calendar-day stack. The same nonzero contributions drive its bars and tooltip,
/// and the total is derived from them so those two representations cannot drift.
public struct ProviderUsageDay: Identifiable, Equatable, Sendable {
    public struct Contribution: Identifiable, Equatable, Sendable {
        public let provider: ProviderID
        public let tokens: Int
        public var id: ProviderID { provider }
    }

    public let date: Date
    public let providers: [Contribution]
    public var id: Date { date }
    public var tokens: Int { providers.reduce(0) { $0 + $1.tokens } }

    /// Keep the readout on the opposite half so it cannot cover this day's stack.
    public func prefersLeadingCallout(in days: [ProviderUsageDay]) -> Bool {
        guard let index = days.firstIndex(where: { $0.date == date }) else { return false }
        return index >= days.count / 2
    }
}

extension DashboardViewModel {
    public var overviewProviderTrend: [ProviderUsageDay] {
        UsageAnalytics.providerTrend(
            snapshots: snapshots, hiddenProviders: hiddenProviders,
            range: range, calendar: analyticsCalendar, now: now()
        )
    }
}

extension UsageAnalytics {
    static func providerTrend(
        snapshots: [ProviderSnapshot],
        hiddenProviders: Set<ProviderID>,
        range: UsageRange,
        calendar: Calendar,
        now: Date
    ) -> [ProviderUsageDay] {
        var byDay: [Date: [ProviderID: Int]] = [:]
        for snapshot in snapshots where !hiddenProviders.contains(snapshot.providerID) {
            for (day, tokens) in snapshot.dailyTotals ?? [:] {
                byDay[calendar.startOfDay(for: day), default: [:]][snapshot.providerID, default: 0] += tokens
            }
        }
        let totals = byDay.mapValues { $0.values.reduce(0, +) }
        // Reuse the overview's range and gap-day rules; daylight-saving days use Calendar.
        return trend(dailyTotals: totals, range: range, calendar: calendar, now: now).map { point in
            ProviderUsageDay(date: point.date, providers: ProviderID.allCases.compactMap { id in
                guard let tokens = byDay[point.date]?[id], tokens > 0 else { return nil }
                return ProviderUsageDay.Contribution(provider: id, tokens: tokens)
            })
        }
    }
}
