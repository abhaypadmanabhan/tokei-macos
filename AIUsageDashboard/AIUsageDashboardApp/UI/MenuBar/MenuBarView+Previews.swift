import SwiftUI
import AIUsageDashboardCore

/// The menu-bar quota fill bar: a muted track with a threshold-coloured fill that
/// animates 0→value on appear (final state only under Reduce Motion), plus an
/// optional red pace notch marking where this window stood one period ago. The notch
/// is 10pt tall over the 6pt track so its nubs stay visible even when they sit over
/// the fill, and it never renders when there is no prior baseline.
struct MenuQuotaBar: View {
    let pct: Double
    let fillColor: Color
    /// Previous-period used% (0…100); `nil` = no baseline → no notch.
    let baseline: Double?
    /// Share of the window that has passed (0…100); `nil` = no honest pace → no tick.
    let elapsedPercent: Double?
    let reduceMotion: Bool

    @State var filled = false

    var body: some View {
        let clamped = max(0, min(100, pct))
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(PadzyTheme.muted.opacity(0.25))
                    .frame(height: 6)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(fillColor)
                    .frame(width: geo.size.width * CGFloat(clamped / 100.0) * (filled ? 1 : 0), height: 6)
                    .animation(LiveNumberMotion.animation(reduceMotion: reduceMotion), value: clamped)
                if let baseline {
                    let position = geo.size.width * CGFloat(max(0, min(100, baseline)) / 100.0)
                    Rectangle()
                        .fill(PadzyTheme.danger)
                        .frame(width: 2, height: 10)
                        .offset(position: min(max(0, position - 1), geo.size.width - 2))
                        .help("Last period: \(Int((100 - baseline).rounded()))% left")
                        .accessibilityHidden(true)
                }
                if let elapsedPercent {
                    ElapsedTick(elapsedPercent: elapsedPercent, width: geo.size.width, height: 14)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: elapsedPercent == nil ? 10 : 14)
        .onAppear {
            if reduceMotion { filled = true } else { withAnimation(PadzyMotion.settle) { filled = true } }
        }
    }
}

// MARK: - Previews

@MainActor
func popoverVM() -> DashboardViewModel {
    for id in ProviderID.allCases { ProviderVisibility.setHidden(false, for: id) }
    let model = DashboardViewModel()
    model.lastSyncedAt = Date()
    let today = DateHelpers.startOfToday()
    let calendar = Calendar.current
    var totals: [Date: Int] = [:]
    let values = [4_200_000, 9_800_000, 7_400_000, 15_200_000, 11_100_000, 18_600_000, 12_500_000]
    for (index, value) in values.enumerated() {
        if let day = calendar.date(byAdding: .day, value: -(values.count - 1 - index), to: today) {
            totals[day] = value
        }
    }
    model.snapshots = [
        ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
            quotaWindows: [QuotaWindow(providerID: .claudeCode, type: .weekly, used: 71, limit: 100,
                                       resetAt: Date().addingTimeInterval(4 * 86_400),
                                       confidence: .providerReported, source: "preview")],
            todayUsage: TokenUsage(inputTokens: 9_000_000, outputTokens: 3_500_000, confidence: .exact),
            weekUsage: .unavailable,
            dailyTotals: totals
        ),
        ProviderSnapshot(
            providerID: .codex, displayName: "Codex", authStatus: .authenticated,
            quotaWindows: [QuotaWindow(providerID: .codex, type: .session, used: 41, limit: 100,
                                       resetAt: Date().addingTimeInterval(3 * 3600),
                                       confidence: .providerReported, source: "preview")],
            todayUsage: TokenUsage(inputTokens: 2_400_000, outputTokens: 800_000, confidence: .localParsed),
            weekUsage: .unavailable
        ),
        ProviderSnapshot(
            providerID: .cursor, displayName: "Grok Build", authStatus: .authenticated,
            todayUsage: TokenUsage(inputTokens: 1_100_000, confidence: .localParsed),
            weekUsage: .unavailable,
            warnings: [ProviderWarning(message: "Plan: Pro", level: .info)]
        )
    ]
    return model
}

#Preview("Popover · live") {
    MenuBarView().environmentObject(popoverVM())
        .environment(BurnBoard(snapshot: .sample(now: Date())))
}

#Preview("Popover · fresh install") {
    MenuBarView().environmentObject(popoverVM())
        .environment(BurnBoard(snapshot: .empty(now: Date())))
}

#Preview("Popover · empty") {
    for id in ProviderID.allCases { ProviderVisibility.setHidden(false, for: id) }
    let model = DashboardViewModel()
    return MenuBarView().environmentObject(model)
        .environment(BurnBoard(snapshot: .empty(now: Date())))
}

extension DashboardViewModel {
    /// The words after a today headline: cache reads named as their own number, never
    /// folded into it (issue #80). Used by the menu bar. After midnight the
    /// saved counts are yesterday's, so no number is shown while the headline is hidden.
    var todayCacheReadPhrase: String {
        let reads = todayIsUnknown ? 0 : menuBarTodayCacheReads
        return reads > 0 ? "+ \(TokenFormatter.format(reads)) cache reads" : "excl. cache reads"
    }
}
