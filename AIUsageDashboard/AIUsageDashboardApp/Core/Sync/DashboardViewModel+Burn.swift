import Foundation
import os

extension DashboardViewModel {
    /// Serializes evaluations with their state writes. The generation check prevents an
    /// older saved/live refresh from publishing after a newer one. Heavy work always runs
    /// off the main actor (92-day fixtures exceed the 5 ms budget).
    func recomputeBurn(
        saved: Bool,
        unusedDollarsSentence: @escaping @Sendable
            ([ProviderSnapshot], [QuotaSample], [ProviderID: Double], Date) -> String?
            = {
                PaidCapacityUsed.unusedDollarsSentence(snapshots: $0, samples: $1, monthlyUSD: $2, now: $3)
            }
    ) async {
        reloadRoutingPreferences()
        burnGeneration += 1
        let generation = burnGeneration
        let previous = burnTask
        let snapshots = visibleSnapshots
        let hiddenProviders = hiddenProviders
        let excludedProviders = routingExcludedProviders
        let calendar = analyticsCalendar
        let now = now()
        let costs = MaxxerPlanCostStore(defaults: burnDefaults)
        let plans = Dictionary(uniqueKeysWithValues: ProviderID.allCases.compactMap { id in
            costs.monthlyUSD(for: id.rawValue).map { (id, $0) }
        })
        let task = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.burnGeneration == generation else { return }
            let state = await self.burnStateStore.load()
            var capacitySamples = await self.burnQuotaSeriesStore.allSamples()
            #if DEBUG
            capacitySamples = Self.demoCapacitySamples(capacitySamples)
            #endif
            let samples = capacitySamples
            let pricingSource = self.burnPricing
            let (capacity, unusedSentence, evaluation) = await Task.detached(priority: .utility) {
                let capacity = OverviewCapacity(snapshots: snapshots, samples: samples, monthlyUSD: plans,
                                                excludedProviders: excludedProviders, now: now)
                let unusedSentence = unusedDollarsSentence(snapshots, samples, plans, now)
                let evaluation = BurnEngine.evaluate(snapshots: snapshots, monthlyPlanUSD: plans, quotaSamples: samples,
                                    state: state, now: now, calendar: calendar, pricing: pricingSource(),
                                    hiddenProviders: hiddenProviders, emitMoments: !saved)
                return (capacity, unusedSentence, evaluation)
            }.value
            guard !Task.isCancelled, self.burnGeneration == generation else { return }
            self.overviewCapacity = capacity
            self.unusedPaidPlansSentence = unusedSentence
            if !self.burn.hasSameContent(as: evaluation.snapshot) {
                self.burn = evaluation.snapshot
            }
            // A saved snapshot is a preview, not new evidence. In particular it must not
            // lower the stored tier and then celebrate the same tier on the live refresh.
            guard !saved else { return }
            await self.syncEngine.publishBurn(evaluation.snapshot)
            do { try await self.burnStateStore.save(evaluation.state) } catch {
                Logger(subsystem: "ai.padzy.tokei", category: "Burn")
                    .error("Could not save burn achievements; will retry on the next refresh.")
            }
            guard !Task.isCancelled, self.burnGeneration == generation else { return }
            let notifyBurn = self.notifyBurn
            Task { await notifyBurn(evaluation.snapshot, calendar, snapshots) }
        }
        burnTask = task
        await task.value
    }
    #if DEBUG
    public nonisolated static func demoCapacitySamples(_ original: [QuotaSample]) -> [QuotaSample] {
        var samples = original
        if UserDefaults.standard.string(forKey: "TokeiProofFixture") == "demo",
           UserDefaults.standard.bool(forKey: "TokeiDemoCapacityMissing") {
            samples.removeAll { $0.providerID == .claudeCode }
        }
        if UserDefaults.standard.string(forKey: "TokeiProofFixture") == "demo",
           UserDefaults.standard.bool(forKey: "TokeiDemoCapacityTwoWeeks") {
            samples += samples.map { sample in
                QuotaSample(providerID: sample.providerID, accountID: sample.accountID,
                            windowType: sample.windowType, bucketKey: sample.bucketKey,
                            usedPercent: 15, used: sample.limit * 0.15, limit: sample.limit,
                            resetAt: sample.resetAt?.addingTimeInterval(-8 * 86_400),
                            sampledAt: sample.sampledAt.addingTimeInterval(-8 * 86_400))
            }
        }
        if UserDefaults.standard.string(forKey: "TokeiProofFixture") == "demo",
           UserDefaults.standard.bool(forKey: "TokeiDemoCapacityFourWeeks") {
            let current = samples
            // Separate fictional reset periods, with an optional missing second-oldest week.
            for offset in 1...3 {
                if offset == 2 && UserDefaults.standard.bool(forKey: "TokeiDemoCapacityGap") { continue }
                samples += current.map { sample in
                    let shift = -Double(offset) * PaidCapacityUsed.lookback
                    let percent = Double(55 - offset * 12)
                    return QuotaSample(providerID: sample.providerID, accountID: sample.accountID,
                                       windowType: sample.windowType, bucketKey: sample.bucketKey,
                                       usedPercent: percent, used: sample.limit * percent / 100, limit: sample.limit,
                                       resetAt: sample.resetAt?.addingTimeInterval(shift),
                                       sampledAt: sample.sampledAt.addingTimeInterval(shift))
                }
            }
        }
        if UserDefaults.standard.string(forKey: "TokeiProofFixture") == "demo",
           UserDefaults.standard.bool(forKey: "TokeiDemoCapacityLowUse") {
            samples = samples.map { sample in
                QuotaSample(providerID: sample.providerID, accountID: sample.accountID,
                            windowType: sample.windowType, bucketKey: sample.bucketKey,
                            usedPercent: 10, used: sample.limit * 0.1, limit: sample.limit,
                            resetAt: sample.resetAt, sampledAt: sample.sampledAt)
            }
        }
        return samples
    }
    #endif

}
