import Foundation

extension WidgetSnapshot {
    /// Use the same token buckets and API-equivalent pricing as the menu bar and Overview.
    public static func make(
        from snapshots: [ProviderSnapshot], hidden: Set<ProviderID>, previous: Self?,
        showingSaved: Bool, now: Date, excludedProviders: Set<ProviderID> = [],
        planCosts: MaxxerPlanCostStore? = nil
    ) -> Self {
        let snapshots = SharedQuotaPool.deduplicated(snapshots, now: now)
        let visible = snapshots.filter { !hidden.contains($0.providerID) }
        let hiddenIDs = Set(hidden.map(\.rawValue))
        let issue = highestPriorityIssue(in: visible)
        let calendar = Calendar.current
        // Keep a recent aggregate through a transient failure. With no current data,
        // retain the last usable aggregate even after that refresh window has elapsed.
        if visible.contains(where: { $0.authStatus == .error && $0.todayUsage.totalTokens == nil }),
           let previous, previous.hiddenProviders == hiddenIDs, let usage = previous.usage {
            let hasCurrentUsage = visible.contains { snapshot in
                hasTokenCount(snapshot) && calendar.isDate(snapshot.lastSyncedAt ?? now, inSameDayAs: now)
            }
            // Once the widget has shown partial live results, keep accepting updates during that failure.
            let hadCompleteOrSavedUsage = previous.issue == nil || previous.showingSavedUsage
            let withinGracePeriod = now < (previous.staleDate(lowPower: true) ?? now)
            if !hasCurrentUsage || (hadCompleteOrSavedUsage && withinGracePeriod) {
                return Self(usage: usage, issue: issue, showingSavedUsage: true, hiddenProviders: hiddenIDs)
            }
        }
        let latest = visible.filter(hasTokenCount).compactMap(\.lastSyncedAt).max()
            ?? visible.compactMap(\.lastSyncedAt).max() ?? now
        let day = calendar.startOfDay(for: showingSaved ? min(latest, now) : now)
        let usage = projectUsage(visible, day: day, now: now, calendar: calendar)
        let briefing = showingSaved ? nil : MorningBriefing.make(
            snapshots: visible, now: now, planCosts: planCosts, excludedProviders: excludedProviders
        )
        let expires = briefing.flatMap { briefing in
            briefing.window.observedAt.map { min($0.addingTimeInterval(1800), briefing.window.resetAt) }
        }
        return Self(usage: usage, issue: issue, showingSavedUsage: showingSaved, hiddenProviders: hiddenIDs,
                    wasteSentence: briefing?.wasteSentence, wasteExpiresAt: expires)
    }

    private static func projectUsage(
        _ snapshots: [ProviderSnapshot], day: Date, now: Date, calendar: Calendar
    ) -> Usage? {
        let today = snapshots.filter { snapshot in
            snapshot.lastSyncedAt.map { calendar.isDate($0, inSameDayAs: day) } ?? true
        }
        let usageToday = today.filter(hasTokenCount).map(\.todayUsage)
        let tokens = TokenArithmetic.sum(usageToday.compactMap(\.totalTokens))
        let totals = UsageAnalytics.aggregateDailyTotals(snapshots: snapshots, calendar: calendar)
        let days = (-6...0).compactMap { calendar.date(byAdding: .day, value: $0, to: day) }
        let bars = days.map { totals[$0] ?? 0 }
        guard tokens > 0 || bars.contains(where: { $0 > 0 }) else { return nil }
        let cost = UsageAnalytics.costSummary(
            snapshots: snapshots, range: .today, pricing: PricingEngine(table: PricingService.cachedTable()),
            calendar: calendar, now: day
        )
        let contributors = snapshots.filter { hasTokenCount($0) || $0.dailyTotals?.isEmpty == false }
        let observedAt = min(contributors.compactMap(\.lastSyncedAt).min() ?? now, now)
        let isEstimated = usageToday.contains { $0.confidence == .estimated }
        return Usage(
            todayTokens: usageToday.isEmpty ? nil : tokens, todayUSD: cost.todayUSD,
            sevenDayTokens: bars.contains { $0 > 0 } ? bars : nil,
            topModel: leadingModel(in: snapshots, days: Set(days), calendar: calendar),
            isEstimated: isEstimated, observedAt: observedAt, day: day
        )
    }

    private static func hasTokenCount(_ snapshot: ProviderSnapshot) -> Bool {
        snapshot.todayUsage.totalTokens != nil && snapshot.todayUsage.confidence != .unavailable
    }

    private static func leadingModel(in snapshots: [ProviderSnapshot], days: Set<Date>, calendar: Calendar) -> String? {
        var counts: [String: Int] = [:]
        for snapshot in snapshots {
            for (date, models) in snapshot.dailyModelUsage ?? [:] where days.contains(calendar.startOfDay(for: date)) {
                for (model, usage) in models where (usage.totalTokens ?? 0) > 0 {
                    counts[model] = TokenArithmetic.adding(counts[model, default: 0], usage.totalTokens ?? 0)
                }
            }
        }
        return counts.max { lhs, rhs in
            lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value
        }?.key
    }

    private static func highestPriorityIssue(in snapshots: [ProviderSnapshot]) -> Issue? {
        for (status, kind) in [
            (AccountQuotaStatus.expiredCredentials, IssueKind.signIn),
            (.requestFailed, .unreachable),
            (.cooldown, .cooldown)
        ] {
            let provider = snapshots.first { snapshot in
                snapshot.accounts?.contains { $0.quotaStatus == status } == true
                    || (status == .requestFailed && snapshot.authStatus == .error)
            }
            if let provider { return Issue(kind: kind, provider: provider.displayName) }
        }
        return nil
    }
}
