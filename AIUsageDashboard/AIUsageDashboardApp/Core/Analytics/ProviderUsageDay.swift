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
    /// The same visible subscription pools used by paid-capacity reporting, ordered by
    /// usage in the selected range. API spend and providers without a plan stay out.
    public var overviewUnpricedPlans: [UnpricedPlan] {
        let costs = MaxxerPlanCostStore(defaults: burnDefaults)
        let usage = Dictionary(providerSplit.map { ($0.provider, $0.tokens) }, uniquingKeysWith: +)
        return snapshots.filter {
            !hiddenProviders.contains($0.providerID)
                && costs.monthlyUSD(for: $0.providerID.rawValue) == nil
                && $0.quotaWindows.contains(where: RoutePlan.isPlanWindow)
        }.map { UnpricedPlan(providerID: $0.providerID, name: $0.displayName) }
        .sorted {
            let lhs = usage[$0.providerID] ?? 0
            let rhs = usage[$1.providerID] ?? 0
            return lhs == rhs ? $0.providerID.rawValue < $1.providerID.rawValue : lhs > rhs
        }.prefix(2).map { $0 }
    }

    /// Independent of the chart range: an idle subscription must not disappear on 7D.
    public var overviewIdlePaidPlans: [IdlePaidPlan] {
        let costs = MaxxerPlanCostStore(defaults: burnDefaults)
        let now = now()
        let today = analyticsCalendar.startOfDay(for: now)
        let days = UsageAnalytics.providerTrend(
            snapshots: snapshots, hiddenProviders: hiddenProviders,
            range: .lifetime, calendar: analyticsCalendar, now: now
        )
        var lastUsed: [ProviderID: Date] = [:]
        for day in days where day.date <= today {
            for contribution in day.providers { lastUsed[contribution.provider] = day.date }
        }
        return ProviderID.allCases.compactMap { id -> IdlePaidPlan? in
            // No history means no known age; do not invent a "not used in N days" claim.
            guard let cost = costs.monthlyUSD(for: id.rawValue), let last = lastUsed[id],
                  let idleDays = analyticsCalendar.dateComponents([.day], from: last, to: today).day,
                  idleDays >= 5,
                  let nextMidnight = analyticsCalendar.date(byAdding: .day, value: 1, to: last) else { return nil }
            // A used window opened after the last local use day proves newer use elsewhere.
            // Older or undated windows cannot establish that the plan is active again.
            let hasNewQuotaUse = snapshots.filter { $0.providerID == id }.contains { snapshot in
                snapshot.quotaWindows.contains { window in
                    guard let used = window.used, used > 0,
                          let reset = window.resetAt, reset > now,
                          let duration = window.windowDuration, duration > 0 else { return false }
                    let start = reset.addingTimeInterval(-duration)
                    return start >= nextMidnight && start <= now
                }
            }
            guard !hasNewQuotaUse else { return nil }
            let name = snapshots.first { $0.providerID == id }?.displayName ?? id.rawValue
            return IdlePaidPlan(providerID: id, name: name, monthlyUSD: cost, idleDays: idleDays)
        }
        .sorted {
            if $0.monthlyUSD != $1.monthlyUSD { return $0.monthlyUSD > $1.monthlyUSD }
            return $0.providerID.rawValue < $1.providerID.rawValue
        }
        .prefix(2).map { $0 }
    }

    public var overviewProviderTrend: [ProviderUsageDay] {
        UsageAnalytics.providerTrend(
            snapshots: snapshots, hiddenProviders: hiddenProviders,
            range: range, calendar: analyticsCalendar, now: now()
        )
    }
}

public struct IdlePaidPlan: Identifiable, Equatable, Sendable {
    public let providerID: ProviderID
    public let name: String
    public let monthlyUSD: Double
    public let idleDays: Int
    public var id: ProviderID { providerID }

    public var text: String {
        let amount = monthlyUSD.formatted(.number.locale(Locale(identifier: "en_US"))
            .precision(.fractionLength(0...2)))
        return "\(name): paid $\(amount)/month, not used in \(idleDays) days"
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

public struct UnpricedPlan: Identifiable, Equatable, Sendable {
    public let providerID: ProviderID
    public let name: String
    public var id: ProviderID { providerID }
    public var text: String { "Add what you pay for \(name) to see when it goes to waste" }
}
