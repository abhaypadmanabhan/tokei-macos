import SwiftUI
import AIUsageDashboardCore

// Small shared conversions the drill-in's sections lean on — percent, pace, window naming.
// They sit apart from the view file because every section file uses them and none owns them.

extension ProviderDetailView {
    var headerWithSharingNotice: some View {
        VStack(alignment: .leading, spacing: PadzySpace.xxl) {
            header
            grokSharingNotice
        }
    }

    /// A single neutral line, even if the provider carries duplicate family notices.
    /// Other info metadata remains hidden here.
    @ViewBuilder
    var grokSharingNotice: some View {
        if snapshot.warnings.contains(where: {
            $0.level == .info && $0.message == SharedQuotaPool.unknownGrokFamilyNotice
        }) {
            Text(SharedQuotaPool.unknownGrokFamilyNotice)
                .font(.sans(size: 15))
                .foregroundColor(PadzyTheme.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Shared helpers

    /// Utilization percent for a window, matching the app's established gauge idiom
    /// (`used / limit` when a limit is present, else `used` is already a percent).
    func usedPercent(_ window: QuotaWindow) -> Double? {
        guard let used = window.used else { return nil }
        if let limit = window.limit, limit > 0 { return used / limit * 100 }
        return used
    }

    /// Used vs elapsed share of the window; `nil` when there is no honest pace.
    func pace(_ window: QuotaWindow, now: Date = Date()) -> QuotaPace? {
        QuotaPace(window: window, now: now)
    }

    /// This week's tokens: the provider's own weekly metric, else the trailing
    /// 7 days of trend, else unknown.
    var weekTokens: Int? {
        if let week = snapshot.weekUsage.totalTokens { return week }
        guard !trend.isEmpty else { return nil }
        return trend.suffix(7).reduce(0) { $0 + $1.tokens }
    }

    /// The provider's own trailing-7-day average (the 7 days before the latest),
    /// used for the today-vs-average delta. `nil` until there's ≥8 days of trend.
    var ownWeekAvg: Int? {
        guard trend.count >= 8 else { return nil }
        let prior = Array(trend.dropLast().suffix(7))
        guard !prior.isEmpty else { return nil }
        return prior.reduce(0) { $0 + $1.tokens } / prior.count
    }

    /// Human window label for rows + the gauge (`.label` wins; else a friendly name).
    func windowDisplayName(_ window: QuotaWindow) -> String {
        QuotaWindowName.display(type: window.type, label: window.label)
    }

    /// Lowercased window phrase for the insight sentence ("weekly window", "quota").
    func insightWindowName(_ window: QuotaWindow) -> String {
        let name = windowDisplayName(window)
        let base = name == SharedQuotaPool.superGrokLabel ? name : name.lowercased()
        return base.contains("quota") ? base : "\(base) window"
    }
}
