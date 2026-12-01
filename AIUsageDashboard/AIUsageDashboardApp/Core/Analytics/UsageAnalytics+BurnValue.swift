import Foundation

extension UsageAnalytics {
    /// Value's paired-provider rule, with value inputs instead of a defaults-backed store.
    /// Kept in Analytics so Burn can evaluate off-actor without reading preferences or a
    /// changing pricing cache. Parity with MaxxerValueEngine is covered by BurnEngineTests.
    static func burnMonthMultiple(
        snapshots: [ProviderSnapshot], monthlyPlanUSD: [ProviderID: Double],
        pricing: PricingEngine, now: Date, calendar: Calendar
    ) -> Double? {
        guard let month = calendar.dateInterval(of: .month, for: now) else { return nil }
        var value = 0.0, plans = 0.0
        for snapshot in snapshots {
            guard let plan = monthlyPlanUSD[snapshot.providerID], plan > 0, plan.isFinite else { continue }
            let amount: Double?
            if let days = snapshot.dailyModelUsage {
                let models = UsageAggregation.sumModels(days.compactMap { date, models in
                    date >= month.start && date <= now ? models : nil
                })
                let active = models.filter { ($0.value.allTokensIncludingCacheReads ?? 0) > 0 }
                let priced = active.sorted { $0.key < $1.key }.compactMap { pricing.cost(model: $0.key, tokens: $0.value) }
                amount = active.isEmpty ? 0 : (priced.isEmpty ? nil : priced.reduce(0, +))
            } else {
                amount = burnLegacyMonthValue(snapshot, pricing: pricing, month: month, now: now)
            }
            if let amount { value += amount; plans += plan }
        }
        return plans > 0 ? value / plans : nil
    }

    private static func burnLegacyMonthValue(
        _ snapshot: ProviderSnapshot, pricing: PricingEngine, month: DateInterval, now: Date
    ) -> Double? {
        guard let usage = snapshot.monthUsage, usage.confidence != .unavailable,
              let total = usage.allTokensIncludingCacheReads else { return nil }
        let model: String
        switch snapshot.providerID {
        case .claudeCode: model = "claude-sonnet-4-6"
        case .codex: model = "gpt-5"
        case .cursor: model = "cursor-composer"
        case .antigravity, .cline, .opencode, .gemini, .copilot, .grok: return nil
        }
        guard let amount = pricing.cost(model: model, tokens: usage) else { return nil }
        guard snapshot.dailyTotals != nil || snapshot.dailyAllKindTotals != nil else { return amount }
        let mtd = monthToDateAllTokens(snapshot, month: month, now: now)
        guard total > 0 else { return mtd == 0 ? amount : nil }
        return amount * min(Double(mtd) / Double(total), 1)
    }

    /// Month-to-date tokens of every kind, for scaling a rolling-window price. `dailyTotals`
    /// excludes cache reads (issue #80), so the per-day cache reads are added back; a
    /// snapshot saved before #80 has no cache-read field and all-kind `dailyTotals`.
    static func monthToDateAllTokens(_ snapshot: ProviderSnapshot, month: DateInterval, now: Date) -> Int {
        let inMonth: (Date) -> Bool = { $0 >= month.start && $0 <= now }
        var totals = snapshot.dailyTotals ?? [:]
        totals.merge(snapshot.dailyCacheReadTotals ?? [:], uniquingKeysWith: TokenArithmetic.adding)
        totals.merge(snapshot.dailyAllKindTotals ?? [:]) { _, reported in reported }
        return TokenArithmetic.sum(totals.filter { inMonth($0.key) }.values.map { max(0, $0) })
    }
}
