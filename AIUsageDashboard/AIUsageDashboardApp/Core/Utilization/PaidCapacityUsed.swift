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
                for window in windows {
                    let bucket = window.bucketKey ?? "\(snapshot.providerID.rawValue)_\(window.type.rawValue)"
                    let matching = recent.filter { sample in
                        sample.providerID == snapshot.providerID && sample.accountID == source.0
                            && (accounts.isEmpty || source.0 != nil)
                            && sample.windowType == window.type && sample.bucketKey == bucket
                    }
                    let readings = QuotaResetPeriods.group(matching).compactMap { period in
                        period.samples.filter { sample in
                            period.resetAt.map { sample.sampledAt < $0 } ?? true
                        }.max { $0.sampledAt < $1.sampledAt }.map {
                            AgentPaidCapacityReading(usedPercent: $0.usedPercent,
                                                     sampledAt: $0.sampledAt, resetAt: period.resetAt)
                        }
                    }.sorted { $0.sampledAt < $1.sampledAt }
                    let percent = mean(readings.map(\.usedPercent))
                    entries.append(AgentPaidCapacityWindow(provider: snapshot.providerID.rawValue, plan: plan,
                                                           window: window.type.rawValue,
                                                           bucket: AgentSnapshot.publicQuotaText(bucket)
                                                            ?? window.type.rawValue,
                                                           usedPercent: percent, readings: readings))
                }
            }
        }
        return AgentPaidCapacityUsed(since: since, through: now, usedPercent: totalPercent(entries), windows: entries,
                                     excluded: excluded)
    }

    /// Both weeks use the same observed-window calculation and the same weighting.
    /// The boundary reading belongs to the current week only.
    public static func comparisonPercentages(
        snapshots: [ProviderSnapshot], samples: [QuotaSample], now: Date
    ) -> (current: Double, previous: Double)? {
        let boundary = now.addingTimeInterval(-lookback)
        let current = calculate(snapshots: snapshots, samples: samples, now: now)
        let previous = calculate(snapshots: snapshots,
                                 samples: samples.filter { $0.sampledAt < boundary }, now: boundary)
        func shared(_ windows: [AgentPaidCapacityWindow], with other: [AgentPaidCapacityWindow])
            -> [AgentPaidCapacityWindow] {
            windows.filter { window in
                window.usedPercent != nil && other.contains {
                    $0.usedPercent != nil && $0.plan == window.plan
                        && $0.window == window.window && $0.bucket == window.bucket
                }
            }
        }
        guard let currentPercent = totalPercent(shared(current.windows, with: previous.windows)),
              let previousPercent = totalPercent(shared(previous.windows, with: current.windows)) else { return nil }
        return (currentPercent, previousPercent)
    }

    private static func totalPercent(_ windows: [AgentPaidCapacityWindow]) -> Double? {
        // Preserve source order, including floating-point summation order for CLI output.
        var seen: Set<String> = []
        let plans = windows.map(\.plan).filter { seen.insert($0).inserted }
        return mean(plans.compactMap { plan in
            mean(windows.filter { $0.plan == plan }.compactMap(\.usedPercent))
        })
    }

    /// The same window weighting used by the overall metric, for one account plan.
    public static func usedPercent(forPlan plan: String, in metric: AgentPaidCapacityUsed) -> Double? {
        mean(metric.windows.filter { $0.plan == plan }.compactMap(\.usedPercent))
    }

    /// Uses the same observed seven-day utilization as the capacity metric. Prices
    /// are provider-level settings, applied once to each observed account plan.
    public static func unusedDollarsSentence(snapshots: [ProviderSnapshot], samples: [QuotaSample],
                                             monthlyUSD: [ProviderID: Double], now: Date) -> String? {
        let metric = calculate(snapshots: snapshots, samples: samples, now: now)
        let dollars = unusedDollarsByPlan(in: metric, monthlyUSD: monthlyUSD)
        let planCount = Set(metric.windows.map(\.plan)).count
        let excluded = !metric.excluded.isEmpty || dollars.count < planCount
        let unused = dollars.keys.sorted().compactMap { dollars[$0] }.reduce(0, +)
        guard let amount = formattedUnusedDollars(unused) else { return nil }
        let coverage = excluded ? "priced plans" : "your paid plans"
        return "Last week: \(amount) of \(coverage) went unused"
    }

    /// Unrounded contributions shared by Overview rows and the unused-dollar total.
    /// A provider price applies once to each account plan with observed usage.
    static func unusedDollarsByPlan(in metric: AgentPaidCapacityUsed,
                                    monthlyUSD: [ProviderID: Double]) -> [String: Double] {
        let plans = Dictionary(grouping: metric.windows, by: \.plan)
        return plans.compactMapValues { windows in
            guard let window = windows.first, let provider = ProviderID(rawValue: window.provider),
                  let price = monthlyUSD[provider], price.isFinite, price > 0,
                  let used = usedPercent(forPlan: window.plan, in: metric) else { return nil }
            return price * (7.0 / 30) * (1 - used / 100)
        }
    }

    static func formattedUnusedDollars(_ unused: Double) -> String? {
        guard unused.isFinite, unused >= 1 else { return nil }
        let dollars = unused.rounded().formatted(.number.locale(Locale(identifier: "en_US"))
            .precision(.fractionLength(0)))
        return "$\(dollars)"
    }

    private static func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
}
