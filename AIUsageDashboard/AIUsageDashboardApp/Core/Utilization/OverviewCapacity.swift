import Foundation

/// Presentation of the shared seven-day metric; no new quota calculation or provider reads.
public struct OverviewCapacity: Equatable, Sendable {
    public struct Row: Identifiable, Equatable, Sendable {
        public let id: String
        public let text: String
        public let providerID: ProviderID?
        public let providerName: String
        public let hasNoReadings: Bool

        public var waitingText: String? {
            hasNoReadings ? "\(providerName): No readings yet. They arrive as you use it." : nil
        }

        public func recoveryLabel(usageEnabled: Bool?) -> String? {
            guard hasNoReadings, usageEnabled == false else { return nil }
            return providerID == .claudeCode ? "Turn on plan usage" : "Turn on live quota"
        }
    }
    public struct Week: Identifiable, Equatable, Sendable {
        public let id: Int
        public let label: String
        public let usedPercent: Double?
        public let coverage: String?

        public var value: String {
            usedPercent.map { "\(Int($0.rounded()))%" } ?? "no readings"
        }
    }

    /// Oldest first; empty until at least two periods have observed usage.
    public let weeks: [Week]
    public let rows: [Row]
    public let total: String
    public let comparison: String?
    public let briefingSentence: String?

    public init(snapshots: [ProviderSnapshot], samples: [QuotaSample],
                monthlyUSD: [ProviderID: Double] = [:], now: Date) {
        let metric = PaidCapacityUsed.calculate(snapshots: snapshots, samples: samples, now: now)
        weeks = Self.history(snapshots: snapshots, samples: samples, now: now, current: metric)
        if let weeks = PaidCapacityUsed.comparisonPercentages(snapshots: snapshots, samples: samples, now: now) {
            let current = Int(weeks.current.rounded())
            let previous = Int(weeks.previous.rounded())
            let difference = Int((weeks.current - weeks.previous).rounded())
            let direction = difference == 0 ? "Same as the week before"
                : "\(difference > 0 ? "Up" : "Down") from \(previous)% the week before"
            if metric.usedPercent.map({ Int($0.rounded()) }) != current {
                let change = difference == 0 ? "same as the week before"
                    : "\(difference > 0 ? "up" : "down") from \(previous)%"
                comparison = "On the plans measured both weeks: \(current)%, \(change)"
            } else {
                comparison = direction
            }
        } else {
            comparison = nil
        }
        if let percent = metric.usedPercent {
            let summary = "Last 7 days: \(Int(percent.rounded()))% of your paid plans used"
            let change = comparison.map { "; " + $0.prefix(1).lowercased() + $0.dropFirst() } ?? ""
            briefingSentence = summary + change + "."
        } else {
            briefingSentence = nil
        }
        let grouped = Dictionary(grouping: metric.windows, by: \.plan)
        let dollars = PaidCapacityUsed.unusedDollarsByPlan(in: metric, monthlyUSD: monthlyUSD)
        rows = grouped.keys.map { plan in
            let provider = grouped[plan]?.first?.provider
            let name = snapshots.first { $0.providerID.rawValue == provider }?.displayName ?? plan
            let count = grouped.keys.filter { $0.hasPrefix("\(provider ?? ""):") }.count
            let label = count > 1 ? "\(name) plan \(plan.split(separator: ":").last ?? "")" : name
            let percent = PaidCapacityUsed.usedPercent(forPlan: plan, in: metric)
            let cost = dollars[plan].flatMap(PaidCapacityUsed.formattedUnusedDollars)
                .map { ", about \($0)" } ?? ""
            let row = Row(id: plan, text: "\(label): \(Self.description(percent))\(cost)",
                          providerID: provider.flatMap(ProviderID.init(rawValue:)),
                          providerName: label, hasNoReadings: percent == nil)
            return (row: row, usedPercent: percent ?? Double.infinity)
        }.sorted {
            if $0.usedPercent != $1.usedPercent { return $0.usedPercent < $1.usedPercent }
            if $0.row.providerName != $1.row.providerName { return $0.row.providerName < $1.row.providerName }
            return $0.row.id < $1.row.id
        }.map(\.row)
        let covered = rows.filter { !$0.hasNoReadings }.count
        let title = covered == rows.count ? "Total" : "Total (\(covered) of \(rows.count) plans)"
        total = "\(title): \(Self.description(metric.usedPercent))"
    }

    private static func history(snapshots: [ProviderSnapshot], samples: [QuotaSample],
                                now: Date, current: AgentPaidCapacityUsed) -> [Week] {
        let metrics = (0..<4).reversed().map { offset in
            let end = now.addingTimeInterval(-Double(offset) * PaidCapacityUsed.lookback)
            // As in the comparison, the boundary reading belongs to the newer week.
            return offset == 0 ? current : PaidCapacityUsed.calculate(
                snapshots: snapshots, samples: samples.filter { $0.sampledAt < end }, now: end)
        }
        guard metrics.filter({ $0.usedPercent != nil }).count >= 2 else { return [] }
        let plans = metrics.map { metric in
            Set(metric.windows.filter { $0.usedPercent != nil }.map(\.plan))
        }
        let coverageDiffers = plans.contains { $0 != plans[0] }
        let labels = ["22–28 days ago", "15–21 days ago", "8–14 days ago", "Last 7 days"]
        return metrics.enumerated().map { index, metric in
            let total = Set(metric.windows.map(\.plan)).count
            return Week(id: index, label: labels[index], usedPercent: metric.usedPercent,
                        coverage: coverageDiffers ? "\(plans[index].count) of \(total) plans" : nil)
        }
    }

    private static func description(_ percent: Double?) -> String {
        guard let percent else { return "not enough readings" }
        let used = Int(percent.rounded())
        return "\(used)% of last 7 days used, \(100 - used)% went unused"
    }
}
