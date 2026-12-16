import Foundation

/// Observed utilization, not a guess about unobserved resets. Each account is a
/// plan; periods are averaged within windows, windows within plans, then plans.
public enum PaidCapacityUsed {
    public static let lookback: TimeInterval = 7 * 86_400

    public static func calculate(snapshots: [ProviderSnapshot], samples: [QuotaSample],
                                 now: Date) -> AgentPaidCapacityUsed {
        let since = now.addingTimeInterval(-lookback)
        let recent = samples.filter {
            $0.sampledAt >= since && $0.sampledAt <= now && $0.usedPercent.isFinite
                && (0...100).contains($0.usedPercent) && $0.limit.isFinite && $0.limit > 0
        }
        var entries: [AgentPaidCapacityWindow] = []
        var excluded: [String] = []
        var plans: [Double] = []
        for snapshot in snapshots.sorted(by: { $0.providerID.rawValue < $1.providerID.rawValue }) {
            let accounts = snapshot.accounts ?? []
            let sources: [(String?, [QuotaWindow])] = accounts.isEmpty
                ? [(nil, snapshot.quotaWindows)] : accounts.map { ($0.accountID, $0.quotaWindows) }
            for (index, source) in sources.enumerated() {
                let plan = "\(snapshot.providerID.rawValue):\(index + 1)"
                let windows = source.1.filter(RoutePlan.isPlanWindow)
                guard !windows.isEmpty else {
                    excluded.append(plan)
                    continue
                }
                var percentages: [Double] = []
                for window in windows {
                    let bucket = window.bucketKey ?? "\(snapshot.providerID.rawValue)_\(window.type.rawValue)"
                    let matching = recent.filter { sample in
                        sample.providerID == snapshot.providerID && sample.accountID == source.0
                            && (accounts.isEmpty || source.0 != nil)
                            && sample.windowType == window.type && sample.bucketKey == bucket
                            && (sample.resetAt.map { sample.sampledAt <= $0 } ?? true)
                    }
                    // nil reset is one unsegmented period, never a fabricated reset.
                    let periods = Dictionary(grouping: matching, by: \.resetAt)
                    let readings = periods.values.compactMap { period in
                        period.max { $0.sampledAt < $1.sampledAt }.map {
                            AgentPaidCapacityReading(usedPercent: $0.usedPercent,
                                                     sampledAt: $0.sampledAt, resetAt: $0.resetAt)
                        }
                    }.sorted { $0.sampledAt < $1.sampledAt }
                    let percent = mean(readings.map(\.usedPercent))
                    if let percent { percentages.append(percent) }
                    entries.append(AgentPaidCapacityWindow(provider: snapshot.providerID.rawValue, plan: plan,
                                                           window: window.type.rawValue,
                                                           bucket: AgentSnapshot.publicQuotaText(bucket)
                                                            ?? window.type.rawValue,
                                                           usedPercent: percent, readings: readings))
                }
                if let percent = mean(percentages) { plans.append(percent) }
            }
        }
        return AgentPaidCapacityUsed(since: since, through: now, usedPercent: mean(plans), windows: entries,
                                     excluded: excluded)
    }

    private static func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
}
