import SwiftUI
import AIUsageDashboardCore

/// Unified provider drill-in (WP-5 "P6 Drill-in", mockup outline L273-407). ONE
/// surface for BOTH full-metrics and plan-only providers — no separate pane.
///
/// Top → bottom: tinted brand header (+ optional route chip, plan label,
/// confidence pill) · meta grid · synthesized ◆ insight · gauge + KPI stats ·
/// (plan-only) plan & credits · quota windows · daily history · token split.
/// Wide layouts (≥720pt content) split the quota list (left) from the
/// history/split column (right); everything reflows to a single column and
/// survives a 640×480 window.
///
/// All inputs are plain values fed by `DashboardView`. Every unknown renders "—",
/// never "0"; per-agent tint is DATA colour and the pink `accent` stays STATE-only
/// (progress, the single ◆ marker, the one primary button).
struct ProviderDetailView: View {
    let snapshot: ProviderSnapshot
    var detailQuota: ProviderDetailQuota?
    /// §4 `trend(for:)` — ranged daily totals, oldest→newest (the 30d history).
    var trend: [(date: Date, tokens: Int)] = []
    /// §4 `peakHour(for:)`.
    var peakHour: (hour: Int, tokens: Int)? = nil
    var lastSyncedAt: Date? = nil
    /// Selected dashboard range — daily history names this, not a hardcoded 30d (D6).
    var historyRange: UsageRange = .thirtyDay

    /// This provider's value-scorecard entry (api-equivalent $, plan $, multiple,
    /// confidence). `nil` when the provider isn't priceable — drives the "—".
    var value: MaxxerProviderValue? = nil
    /// Month-to-date value per model, largest first. Empty hides the section.
    var modelValues: [ModelValueRow] = []
    /// True when this is the emptiest quota-bearing provider — earns the green
    /// "◆ Route work here" chip.
    var isRouteTarget: Bool = false
    /// Plan/tier text (e.g. "$200/mo · 2× Max accounts"), or `nil`.
    var planLabel: String? = nil
    /// The plan-only "Enable online sync" primary action — wired to Settings by
    /// `DashboardView`; a no-op by default.
    var onEnableOnline: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dashboardVisible) var dashboardVisible
    /// Warning messages stay collapsed; the count above is the only always-visible line.
    @State private var warningsExpanded = false

    /// Full content width (incl. horizontal padding) — drives the ≥720pt two-column
    /// split. Compared against `720 + horizontal padding` so the breakpoint tracks
    /// the *content* box, matching the mockup's inner-content ResizeObserver.
    @State private var containerWidth: CGFloat = 0

    private static let hPad: CGFloat = 28

    // MARK: - Derived state

    var quota: ProviderDetailQuota { detailQuota ?? ProviderDetailQuota(snapshot: snapshot, snapshots: []) }

    private var activeWindows: [QuotaWindow] { quota.windows }

    var nonCreditsWindows: [QuotaWindow] {
        activeWindows.filter { $0.type != .credits }
    }

    var creditsWindow: QuotaWindow? {
        activeWindows.first { $0.type == .credits }
    }

    var copilotBillingWindows: [QuotaWindow] {
        guard snapshot.providerID == .copilot else { return [] }
        return activeWindows.filter { $0.type == .credits && $0.used != nil }
    }

    /// Whether ANY local token metric was measured — the honest divider between the
    /// full-metrics surface and the plan-only one (mirrors `ProviderCapabilityTier`).
    var hasLocalTokenData: Bool {
        snapshot.todayUsage.confidence != .unavailable
            || snapshot.weekUsage.confidence != .unavailable
            || (snapshot.monthUsage?.confidence).map { $0 != .unavailable } ?? false
            || (snapshot.lifetimeUsage?.confidence).map { $0 != .unavailable } ?? false
    }

    private var isPlanOnly: Bool { !hasLocalTokenData }

    private var todayTotal: Int? { snapshot.todayUsage.totalTokens }

    /// The tightest (highest-utilization) quota window — drives the gauge + the
    /// pace-based insight. Credits are a balance, shown separately, so excluded.
    var tightestWindow: QuotaWindow? {
        nonCreditsWindows
            .compactMap { window in usedPercent(window).map { (window, $0) } }
            .max(by: { $0.1 < $1.1 })?
            .0
    }

    private var isWide: Bool { containerWidth - Self.hPad * 2 >= 720 }

    /// Claude's extra-usage balance (§4.3), drawn under the quota rows; never a gauge.
    var extraUsageWindow: QuotaWindow? { ExtraUsageCopy.window(in: snapshot) }

    private var showQuotaWindows: Bool { !nonCreditsWindows.isEmpty || extraUsageWindow != nil }
    private var showHistory: Bool { hasLocalTokenData }
    private var showSplitSection: Bool { hasLocalTokenData && (hasSplit || todayTotal != nil) }

    // MARK: - Body

    var body: some View {
        ScrollViewReader { proxy in
            scrollingBody
                #if DEBUG
                .onAppear {
                    // Debug proof route `provider.<id>.scrolled`: capture the drill-in scrolled.
                    guard ProofRoute.scrollsDrillIn else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        proxy.scrollTo(Self.scrolledAnchor, anchor: .top)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: ProofRoute.scrollNotification)) { _ in
                    proxy.scrollTo(Self.scrolledAnchor, anchor: .top)
                }
                #endif
        }
    }

    static let scrolledAnchor = "drill-after-quota"

    private var scrollingBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PadzySpace.xxl) {
                header
                grokSharingNotice
                warningDisclosure
                metaGrid
                if let insight = insightSentence { insightBox(insight) }
                gaugeStatsRow
                if accounts.count > 1 { accountScopeNote }
                if !copilotBillingWindows.isEmpty {
                    copilotBillingSection
                } else if isPlanOnly {
                    planCreditsSection
                }
                bottomRegion
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Self.hPad)
            .padding(.top, 32)
            .padding(.bottom, 40)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: WidthKey.self, value: proxy.size.width)
                }
            )
        }
        .onPreferenceChange(WidthKey.self) { containerWidth = $0 }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PadzyTheme.ground)
    }

    // MARK: - 1 · Header

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            ProviderIcon(provider: snapshot.providerID, size: 28)
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(snapshot.displayName)
                        .font(.sans(size: 20, weight: .semibold))
                        .foregroundColor(PadzyTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if isRouteTarget { routeChip }
                }
                if let planLabel {
                    Text(planLabel)
                        .font(.mono(size: 11))
                        .foregroundColor(PadzyTheme.ink4)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 12)

            ConfidenceBadge(confidence: headerConfidence)
        }
    }

    private var headerConfidence: MetricConfidence {
        [snapshot.todayUsage.confidence, copilotBillingWindows.first?.confidence,
         quota.readingConfidence, value?.confidence].compactMap { $0 }.first { $0 != .unavailable } ?? .unavailable
    }

    private var routeChip: some View {
        HStack(spacing: 6) {
            Text("\u{25C6} Send work here next")
                .font(.sans(size: 11, weight: .semibold))
        }
        .foregroundColor(PadzyTheme.good)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .overlay(
            RoundedRectangle(cornerRadius: PadzyRadius.chip, style: .continuous)
                .stroke(PadzyTheme.good.opacity(0.33), lineWidth: 1)
        )
        .fixedSize()
        .accessibilityLabel("Most headroom — route work here")
    }

    // MARK: - 2 · Meta grid

    private var metaGrid: some View {
        FlowLayout(hSpacing: 32, vSpacing: 14) {
            watchedFile(ProviderMetadata.localPaths(for: snapshot.providerID).first ?? "\u{2014}")
        }
    }

    /// "Watches ~/.claude/projects": the words in the body font, the path in mono.
    private func watchedFile(_ path: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("Watches")
                .font(.sans(size: 13))
                .foregroundColor(PadzyTheme.ink4)
            Text(path)
                .font(.mono(size: 12))
                .foregroundColor(PadzyTheme.ink3)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: 420, alignment: .leading)
    }

    // MARK: - 3 · Insight

    /// Synthesizes the one drill sentence from real data, following the mockup's
    /// drill rules (new-design-logic.js ~L312-319). `nil` → the box is omitted.
    private var insightSentence: String? {
        let today = snapshot.todayUsage

        // 1 — cache-read dominance (only when we can name a value multiple).
        if let total = today.allTokensIncludingCacheReads, total > 0,
           let cacheRead = today.cacheReadTokens, cacheRead > 0,
           let multiple = value?.valueMultiple {
            let share = Double(cacheRead) / Double(total)
            if share >= 0.5 {
                let percent = Int((share * 100).rounded())
                return "Cache reads made up \(percent)% of all token activity today. "
                    + "Heavy reuse keeps real spend well under the \(MaxxerMath.formatMultiple(multiple)) you'd pay on API."
            }
        }

        // 2 — pay-as-you-go: has tokens, no quota ceiling.
        if nonCreditsWindows.isEmpty, copilotBillingWindows.isEmpty, hasLocalTokenData, todayTotal != nil {
            return "Pay-as-you-go, no quota ceiling — spend is metered locally, so there's nothing to run out of."
        }

        // 3 — pace against the tightest window (only when a linear pace is defined).
        if let tightest = tightestWindow, let pace = pace(tightest) {
            let name = insightWindowName(tightest)
            let lead = "Your \(name) is at \(Int(pace.usedPercent.rounded()))% "
                + "with \(Int(pace.elapsedPercent.rounded()))% of it gone"
            switch pace.state {
            case .ahead:
                return "\(lead) — \(PaceCopy.phrase(pace)), so it runs out before the reset at this rate."
            case .behind:
                return "\(lead) — \(PaceCopy.phrase(pace)), room to use before the reset, a good place to route more work."
            case .onPace:
                return "\(lead) — \(PaceCopy.phrase(pace))."
            }
        }

        // 4 — fallback: weekly volume, worth the plan multiple.
        if hasLocalTokenData, let week = weekTokens {
            if let multiple = value?.valueMultiple {
                return "\(TokenFormatter.format(week)) used this week, worth \(MaxxerMath.formatMultiple(multiple)) against plan."
            }
            return "\(TokenFormatter.format(week)) used this week."
        }

        return nil
    }

    private func insightBox(_ sentence: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            Text("\u{25C6}")
                .font(.mono(size: 13.5))
                .foregroundColor(PadzyTheme.ink3)
            Text(sentence)
                .font(.sans(size: 15))
                .foregroundColor(PadzyTheme.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .rollingNumber(snapshot.todayUsage.totalTokens.map(Double.init) ?? snapshot.weekUsage.totalTokens.map(Double.init), reduceMotion: reduceMotion)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous)
                .fill(PadzyTheme.ground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous)
                .stroke(PadzyTheme.hairline, lineWidth: 1)
        )
    }

    // MARK: - 4 · Gauge + stats

    private var gaugeStatsRow: some View {
        VStack(spacing: 0) {
            HairlineDivider()
            HStack(alignment: .center, spacing: PadzySpace.xxxl) {
                statsFlow
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 26)
            HairlineDivider()
        }
    }

    /// A single neutral line, even if the provider carries duplicate family notices.
    /// Other info metadata remains hidden here.
    @ViewBuilder
    private var grokSharingNotice: some View {
        if snapshot.warnings.contains(where: {
            $0.level == .info && $0.message == SharedQuotaPool.unknownGrokFamilyNotice
        }) {
            Text(SharedQuotaPool.unknownGrokFamilyNotice)
                .font(.sans(size: 15))
                .foregroundColor(PadzyTheme.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var nonInfoWarnings: [ProviderWarning] {
        snapshot.warnings.filter { $0.level != .info }
    }

    /// Count stays the full total. At most 8 messages are shown, each capped at
    /// 200 characters, with a trailing "N more" line when the list is cut.
    @ViewBuilder
    private var warningDisclosure: some View {
        let warnings = nonInfoWarnings
        if !warnings.isEmpty {
            let shown = warnings.prefix(Self.maxShownWarnings)
            let more = warnings.count - shown.count
            VStack(alignment: .leading, spacing: 6) {
                Text(warnings.count == 1 ? "1 warning" : "\(warnings.count) warnings")
                    .font(.sans(size: 15))
                    .foregroundColor(PadzyTheme.ink4)
                    .rollingNumber(Double(warnings.count), reduceMotion: reduceMotion)
                DisclosureGroup(isExpanded: $warningsExpanded) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(shown.enumerated()), id: \.offset) { _, warning in
                            Text(Self.boundedWarningMessage(warning.message))
                                .font(.mono(size: 13.5))
                                .foregroundColor(PadzyTheme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if more > 0 {
                            Text("\(more) more")
                                .font(.mono(size: 13.5))
                                .foregroundColor(PadzyTheme.ink)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                    .padding(.top, 2)
                } label: {
                    Text(warningsExpanded ? "Hide" : "Show")
                        .font(.mono(size: 13.5))
                        .foregroundColor(PadzyTheme.ink)
                }
                .tint(PadzyTheme.ink)
            }
        }
    }

    private static let maxShownWarnings = 8
    private static let maxWarningMessageCharacters = 200

    /// Caps a warning at 200 characters. A truncated message ends with `…`.
    private static func boundedWarningMessage(_ message: String) -> String {
        guard message.count > maxWarningMessageCharacters else { return message }
        let end = message.index(message.startIndex, offsetBy: maxWarningMessageCharacters - 1)
        return String(message[..<end]) + "…"
    }

    private var statsFlow: some View {
        FlowLayout(hSpacing: 40, vSpacing: 30) {
            statBlock(caption: "Tokens today",
                      value: TokenFormatter.format(todayTotal),
                      sub: todayTokenSub,
                      known: todayTotal != nil,
                      numeric: todayTotal.map(Double.init),
                      subNumeric: todayDeltaNumeric)
            statBlock(caption: UsageAnalytics.rollingSevenDayLabel,
                      value: TokenFormatter.format(weekTokens),
                      sub: weekDeltaSub,
                      known: weekTokens != nil,
                      numeric: weekTokens.map(Double.init),
                      subNumeric: weekDeltaNumeric)
            statBlock(caption: "Peak hour",
                      value: peakHour.map { AnalyticsFormat.hourLabel($0.hour) } ?? "\u{2014}",
                      sub: peakHour == nil ? "" : "most active",
                      known: peakHour != nil,
                      numeric: peakHour.map { Double($0.hour) })
            statBlock(caption: "Plan value",
                      value: MaxxerMath.formatMultiple(value?.valueMultiple),
                      sub: planValueSub,
                      known: value?.valueMultiple != nil,
                      numeric: value?.valueMultiple,
                      subNumeric: value?.planMonthlyUSD == nil ? nil : value?.apiEquivalentUSD)
        }
    }

    private var todayTokenSub: String {
        // Cache reads are not in the headline (issue #80): name them as their own number.
        let reads = snapshot.todayUsage.cacheReadTokens ?? 0
        let cache = reads > 0 ? "+ \(TokenFormatter.format(reads)) cache reads" : "excl. cache reads"
        let delta = todayDeltaSub
        return delta.isEmpty ? cache : "\(cache) · \(delta)"
    }

    /// A number with its caption under it ("340M" / "Tokens today"), then its context line.
    private func statBlock(
        caption: String,
        value: String,
        sub: String,
        known: Bool,
        numeric: Double? = nil,
        subNumeric: Double? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.mono(size: 26, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(known ? PadzyTheme.ink : PadzyTheme.ink5)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .rollingNumber(numeric, reduceMotion: reduceMotion)
            Text(caption)
                .font(.sans(size: 13, weight: .medium))
                .foregroundColor(PadzyTheme.ink3)
            if !sub.isEmpty {
                Text(sub)
                    .font(.sans(size: 15))
                    .foregroundColor(PadzyTheme.ink5)
                    .lineLimit(1)
                    .rollingNumber(subNumeric, reduceMotion: reduceMotion)
            }
        }
        .fixedSize()
    }

    /// ▲/▼ vs the provider's own trailing-7-day average, when derivable.
    private var todayDeltaRatio: Double? {
        guard let today = todayTotal, let avg = ownWeekAvg, avg > 0 else { return nil }
        return Double(today) / Double(avg)
    }

    private var todayDeltaNumeric: Double? {
        guard let ratio = todayDeltaRatio else { return nil }
        return ratio >= 1.8 ? ratio : abs(ratio - 1) * 100
    }

    private var todayDeltaSub: String {
        guard let ratio = todayDeltaRatio else { return "" }
        let arrow = ratio >= 1 ? "\u{25B2}" : "\u{25BC}"
        let magnitude = ratio >= 1.8
            ? String(format: "%.1f\u{00D7} its avg", ratio)
            : "\(Int((abs(ratio - 1) * 100).rounded()))% vs avg"
        return "\(arrow) \(magnitude)"
    }

    /// Week-over-week delta, when there's ≥14 days of trend to compare.
    private var weekDeltaNumeric: Double? {
        guard trend.count >= 14 else { return nil }
        let last7 = trend.suffix(7).reduce(0) { $0 + $1.tokens }
        let prev7 = trend.dropLast(7).suffix(7).reduce(0) { $0 + $1.tokens }
        guard prev7 > 0 else { return nil }
        return Double(last7 - prev7) / Double(prev7) * 100
    }

    private var weekDeltaSub: String {
        guard let pct = weekDeltaNumeric else { return "" }
        let arrow = pct >= 0 ? "\u{25B2}" : "\u{25BC}"
        return "\(arrow) \(Int(abs(pct).rounded()))% vs prev week"
    }

    private var planValueSub: String {
        guard value?.planMonthlyUSD != nil else { return "no plan cost" }
        return "\(MaxxerMath.formatUSD(value?.apiEquivalentUSD))/mo API-equiv"
    }

    // MARK: - 6/7/8 · Bottom region

    /// One reading order: quota, history, accounts, token split, value by model. Two columns
    /// only where both hold content of about the same height (the quota rows beside the
    /// daily history, on a wide window); everything else runs full width. The old split put
    /// the short quota list beside a tall right column, leaving the left side empty once
    /// scrolled (2026-10-28 captures).
    private var bottomRegion: some View {
        VStack(alignment: .leading, spacing: PadzySpace.xxl) {
            if showQuotaWindows && showHistory && isWide {
                HStack(alignment: .top, spacing: 44) {
                    quotaWindowsSection.frame(maxWidth: .infinity, alignment: .leading)
                    dailyHistorySection.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                if showQuotaWindows { quotaWindowsSection }
                if showHistory { dailyHistorySection }
            }
            Group {
                if showAccounts {
                    accountsSection
                } else if showAccountSetupNotice {
                    MultiAccountNotice(kind: .claudeSetup)
                }
                if showSplitSection { tokenSplitSection }
                if !modelValues.isEmpty { ModelValueSection(rows: modelValues) }
            }
            .id(Self.scrolledAnchor)
        }
    }

}

// MARK: - Flow layout

/// Minimal left-to-right wrapping layout (macOS 14 `Layout`) for the mockup's
/// `flex-wrap` rows: the meta grid, the KPI stats group, and the split legend.
/// Wraps to a new line when the next subview would overflow the proposed width.
struct FlowLayout: Layout {
    var hSpacing: CGFloat = 8
    var vSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        var cursorX: CGFloat = 0
        var cursorY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if cursorX > 0 && cursorX + size.width > maxWidth {
                cursorY += rowHeight + vSpacing
                cursorX = 0
                rowHeight = 0
            }
            cursorX += size.width + hSpacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, cursorX - hSpacing)
        }

        let totalWidth = maxWidth.isFinite ? min(maxWidth, widest) : widest
        return CGSize(width: max(0, totalWidth), height: cursorY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        var cursorX: CGFloat = bounds.minX
        var cursorY: CGFloat = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if cursorX > bounds.minX && cursorX + size.width > bounds.maxX {
                cursorY += rowHeight + vSpacing
                cursorX = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: cursorX, y: cursorY), anchor: .topLeading, proposal: ProposedViewSize(size))
            cursorX += size.width + hSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Content-width preference so the drill can pick its ≥720pt two-column layout.
private struct WidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
