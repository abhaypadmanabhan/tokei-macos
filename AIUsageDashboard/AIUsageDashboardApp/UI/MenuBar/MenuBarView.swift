import SwiftUI
import AIUsageDashboardCore

// swiftlint:disable file_length type_body_length

/// Menu-bar popover (WP-5 rebuild to the "Tokei Dashboard" mockup, outline
/// L566-606): one cohesive panel — TOKENS·TODAY hero with Δ, a plan-value +
/// routing quota reading, the three busiest agents, and the two primary actions
/// (Open Tokei / Quit). Dense tier, all real published snapshot/scorecard state,
/// honest "—" whenever a baseline is missing. The compact status-bar label
/// (`MenuBarLabel`) and `MaxxerMath` are untouched (Round-2 contract).
struct MenuBarView: View {
    @EnvironmentObject private var viewModel: DashboardViewModel
    @ObservedObject private var cacheUpgrade = ParseCacheUpgradeState.shared
    @Environment(BurnBoard.self) private var burnBoard
    /// True only while the panel is open. A celebration plays (and is used up) only where a
    /// person can see it, never in a closed panel whose view SwiftUI kept alive.
    @State private var onScreen = false
    @State private var refreshFeedback = PopoverRefreshFeedback()
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Closes the `MenuBarExtra(.window)` popover before any action that moves
    /// focus elsewhere (open dashboard, quit). `@Environment(\.dismiss)` alone is
    /// unreliable for menu-bar panels across macOS versions, so ALSO locate the
    /// panel in `NSApp.windows` and order it out directly. Matched by class name
    /// ("MenuBarExtraWindow" panel) — never the status-item window
    /// (NSStatusBarWindow) or the dashboard window, so a wrong match can't nuke
    /// the menu-bar item itself.
    private func dismissPopover() {
        dismiss()
        for window in NSApp.windows where window.isVisible {
            if window.identifier?.rawValue == "dashboard-window" { continue }
            let className = String(describing: type(of: window))
            if className.contains("MenuBarExtra") {
                window.close()
            }
        }
    }

    // MARK: Derived state

    /// Visible + available providers with a snapshot, in canonical order.
    private var activeSnapshots: [ProviderSnapshot] {
        ProviderID.allCases.compactMap { providerID -> ProviderSnapshot? in
            guard !ProviderVisibility.isHidden(providerID),
                  viewModel.isAvailable(providerID),
                  let snapshot = viewModel.snapshot(for: providerID) else { return nil }
            return snapshot
        }
    }

    /// A thrown sync keeps its failure row even without a saved reading. An uninstalled
    /// provider has neither data nor a status line, so it leaves the empty state alone.
    private var rowSnapshots: [ProviderSnapshot] {
        ProviderID.allCases.compactMap { providerID -> ProviderSnapshot? in
            guard !ProviderVisibility.isHidden(providerID),
                  let snapshot = viewModel.snapshot(for: providerID),
                  viewModel.isAvailable(providerID) || statusLine(for: snapshot) != nil else { return nil }
            return snapshot
        }
    }

    /// Plan-value scorecard over the visible providers (same engine as the Value
    /// tab). Reads plan costs from `.standard` like every other surface.
    private var scorecard: MaxxerScorecard {
        MaxxerValueEngine.scorecard(
            snapshots: activeSnapshots,
            planCosts: MaxxerPlanCostStore(),
            now: Date()
        )
    }

    private func providerName(_ id: ProviderID) -> String {
        viewModel.snapshot(for: id)?.displayName
            ?? id.rawValue.replacingOccurrences(of: "_", with: " ").capitalized
    }

    /// What the per-agent mini-list shows — flipped by the segmented control so the
    /// user can glance at either today's tokens or each agent's tightest quota.
    private enum AgentMetric: String, CaseIterable { case tokens = "Tokens", quota = "Quota" }
    @State private var agentMetric: AgentMetric = .tokens
    @State private var quotaExpanded = false

    private enum ProviderRowLayout {
        static let tokenIconSize: CGFloat = 16
        static let tokenGap: CGFloat = 9
        static let quotaIconSize: CGFloat = 12
        static let quotaSlotWidth = ProviderIcon.slotWidth
        static let quotaGap = PadzySpace.s
        static let minHeight: CGFloat = 18
    }

    private var providerContentInset: CGFloat {
        agentMetric == .quota
            ? ProviderRowLayout.quotaSlotWidth + ProviderRowLayout.quotaGap
            : ProviderIcon.slotWidth + ProviderRowLayout.tokenGap
    }

    /// The agent's tightest live-quota window %, or `nil` when it exposes none.
    private func tightestPercent(_ id: ProviderID) -> Double? {
        viewModel.gaugeUtilizations.filter { $0.providerID == id }.map(\.usedPercent).max()
    }

    /// Rank once by the selected metric; Quota includes unreadable providers after gauges.
    private var rankedAgents: [ProviderSnapshot] {
        switch agentMetric {
        case .tokens:
            return rowSnapshots
                .sorted { ($0.todayUsage.totalTokens ?? 0) > ($1.todayUsage.totalTokens ?? 0) }
        case .quota:
            return rowSnapshots
                .filter { tightestPercent($0.providerID) != nil || statusLine(for: $0) != nil }
                .sorted { (tightestPercent($0.providerID) ?? -1) > (tightestPercent($1.providerID) ?? -1) }
        }
    }

    /// The cap never conceals a warning or failed reading, even after collapsing.
    private var collapsedQuotaAgents: [ProviderSnapshot] {
        rankedAgents.enumerated().filter { index, snapshot in
            index < 3 || statusLine(for: snapshot) != nil || providerRunOutWarning(snapshot) != nil
        }.map(\.element)
    }

    private var quotaHiddenCount: Int { rankedAgents.count - collapsedQuotaAgents.count }

    private var displayedAgents: [ProviderSnapshot] {
        if agentMetric == .quota {
            return quotaExpanded ? rankedAgents : collapsedQuotaAgents
        }
        // Failures follow the top three healthy rows, keeping every status line reachable.
        return StatusRows.keepingFailures(rankedAgents, limit: 3) { statusLine(for: $0) != nil }
    }

    // MARK: Freshness and provider status (issue #96)

    private var freshness: PopoverFreshness {
        PopoverFreshness(viewModel: viewModel, now: clock, lowPower: lowPowerMode,
            refreshingAfterUpdate: popoverRefreshingAfterUpdate(cacheUpgrade.isRefreshing),
            completedAt: refreshFeedback.completedAt)
    }

    private var lowPowerMode: Bool {
        #if DEBUG
        if DemoFixture.isActive, let value = UserDefaults.standard.string(forKey: "TokeiProofLowPower") {
            return value == "YES"
        }
        #endif
        return ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// Ticks every 15 s while the panel is open, so staleness and "Updated …" age on screen.
    @State private var clock = Date()

    private var numberInk: Color { freshness.isStale ? PadzyTheme.staleInk : PadzyTheme.ink }

    private func statusLine(for snapshot: ProviderSnapshot) -> ProviderStatusLine? {
        ProviderStatusLine.line(for: snapshot, now: clock)
    }

    // MARK: Body

    var body: some View {
        VStack(spacing: 0) {
            // A failed sync replaces the panel only when there is nothing saved to show.
            if let errorMessage = viewModel.errorMessage, activeSnapshots.isEmpty {
                stateSection {
                    SurfaceStateView(
                        kind: .error(headline: "Sync failed", detail: errorMessage),
                        compact: true,
                        onRetry: { Task { await viewModel.refresh() } }
                    )
                }
                footer
            } else if activeSnapshots.isEmpty && viewModel.isLoading {
                stateSection {
                    SurfaceStateView(kind: .loading(message: "Syncing"), compact: true)
                }
                footer
            } else if activeSnapshots.isEmpty && !rowSnapshots.isEmpty {
                // Nothing usable, but a provider is failing: name it with its fix, not
                // "No active agents".
                failingRows
                HairlineDivider()
                footer
            } else if activeSnapshots.isEmpty {
                stateSection {
                    SurfaceStateView(
                        kind: .empty(
                            headline: "No active agents",
                            hint: "Run an AI coding agent, then it shows up here."
                        ),
                        compact: true
                    )
                }
                footer
            } else {
                compactStatusHeader
                HairlineDivider()
                VStack(alignment: .leading, spacing: PadzySpace.s) {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        if let sentence = MorningBriefing.make(
                            snapshots: activeSnapshots, now: context.date, planCosts: MaxxerPlanCostStore(),
                            excludedProviders: RoutingPreferences.excludedProviders(in: .standard)
                        )?.wasteSentence {
                            Text(sentence)
                                .font(.sans(size: 12.5))
                                .foregroundColor(PadzyTheme.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(sentence)
                        }
                    }
                    if let sentence = viewModel.unusedPaidPlansSentence {
                        Text(sentence)
                            .font(.sans(size: 12.5))
                            .foregroundColor(PadzyTheme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    RouteNextView(suggestion: viewModel.routeSuggestion, compact: true, showsHeading: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                HairlineDivider()
                metricToggle
                agents
                HairlineDivider()
                footer
            }
        }
        .frame(width: 300)
        .background(PadzyTheme.menuPanel)
        .clipShape(RoundedRectangle(cornerRadius: PadzyRadius.window, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PadzyRadius.window, style: .continuous)
                .stroke(PadzyTheme.border2, lineWidth: 1)
        )
        .padding(10)
        .background(PadzyTheme.ground)
        .preferredColorScheme(.dark)
        .onExitCommand { dismissPopover() }
        .onAppear {
            onScreen = true
            refreshFeedback = PopoverRefreshFeedback()
            observeRefreshProgress()
            #if DEBUG
            if ProofRoute.wantsPopoverQuota { agentMetric = .quota }
            #endif
        }
        .onDisappear { onScreen = false }
        .onChange(of: viewModel.isLoading || popoverRefreshingAfterUpdate(cacheUpgrade.isRefreshing)) {
            observeRefreshProgress()
        }
        .task {
            while !Task.isCancelled {
                clock = Date()
                try? await Task.sleep(for: .seconds(PopoverFreshness.clockInterval))
            }
        }
        // Expire the brief completion line on time, without a continuously fast clock.
        .task(id: refreshFeedback.completedAt) {
            clock = Date()
            guard let completedAt = refreshFeedback.completedAt else { return }
            let remaining = 5 - Date().timeIntervalSince(completedAt)
            guard remaining > 0 else { return }
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            clock = Date()
        }
        // Reload the previous-period pace baselines after each sync (and on open).
        .task(id: viewModel.lastSyncedAt) {
            await loadPaceBaselines()
        }
    }

    // MARK: Hero

    private func observeRefreshProgress() {
        guard onScreen else { return }
        clock = Date()
        refreshFeedback.observe(updating: viewModel.isLoading,
            refreshingAfterUpdate: popoverRefreshingAfterUpdate(cacheUpgrade.isRefreshing), now: clock)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(viewModel.todayIsUnknown ? "—" : TokenFormatter.format(viewModel.menuBarTodayTotal))
                .font(.mono(size: 30, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(numberInk)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .fixedSize(horizontal: false, vertical: true)
                .rollingNumber(Double(viewModel.menuBarTodayTotal), reduceMotion: reduceMotion)
            Text("tokens today")
                .font(.sans(size: 12))
                .foregroundColor(PadzyTheme.ink3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(viewModel.todayIsUnknown
            ? "Today's tokens unknown" : "\(viewModel.menuBarTodayTotal) tokens today")
    }

    // MARK: Summary (plan value)

    private var compactStatusHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .bottom, spacing: 8) {
                hero
                VStack(alignment: .trailing, spacing: 4) {
                    summary
                    burnBadge
                }
            }
            if let refreshLine = freshness.line {
                Text(refreshLine)
                    .font(.sans(size: 12))
                    .foregroundColor(PadzyTheme.ink3)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private var summary: some View {
        let multiple = scorecard.totalValueMultiple
        return HStack(spacing: 4) {
            Text(MaxxerMath.formatMultiple(multiple))
                .font(.mono(size: 13))
                .foregroundColor(numberInk)
            Text("plan value")
                .font(.sans(size: 12))
                .foregroundColor(PadzyTheme.ink3)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var burnBadge: some View {
        let snapshot = burnBoard.snapshot
        if snapshot.today.goal != nil || snapshot.streak.current > 0 {
            Button(action: openBurn) {
                HStack(spacing: 4) {
                    BurnRing(progress: snapshot.today.progress, diameter: 10, lineWidth: 2,
                             surface: PadzyTheme.menuPanel) { EmptyView() }
                    if snapshot.streak.current > 0 {
                        Text("\(snapshot.streak.current)d")
                            .font(.mono(size: 13))
                            .foregroundColor(PadzyTheme.ink)
                        Text("streak")
                            .font(.sans(size: 12))
                            .foregroundColor(PadzyTheme.ink3)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(BurnCopy.progressText(snapshot.today.progress)) of today's goal, "
                + "\(BurnCopy.todayAmount(snapshot.today)) \(BurnCopy.todayCaption(snapshot.today)), "
                + BurnCopy.streakTitle(snapshot.streak))
            .accessibilityHint("Opens the Burn tab")
            .help("Open Burn in Tokei")
        }
    }

    // MARK: Metric toggle + top agents

    /// Segmented Tokens / Quota control — swaps what the mini-list ranks and shows,
    /// so agent quotas are one glance away without opening the app.
    private var metricToggle: some View {
        HStack(spacing: 2) {
            ForEach(AgentMetric.allCases, id: \.self) { metric in
                Button {
                    withAnimation(reduceMotion ? nil : PadzyMotion.quick) { agentMetric = metric }
                } label: {
                    Text(metric.rawValue)
                        .font(.sans(size: 12, weight: .medium))
                        .foregroundColor(agentMetric == metric ? PadzyTheme.ink : PadzyTheme.ink3)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: PadzyRadius.chip, style: .continuous)
                                .fill(agentMetric == metric ? PadzyTheme.border2 : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show \(metric.rawValue.lowercased())")
                .accessibilityValue(agentMetric == metric ? "selected" : "not selected")
                .accessibilityAddTraits(agentMetric == metric ? [.isSelected, .isButton] : .isButton)
            }
            Spacer(minLength: 0)
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous)
                .fill(PadzyTheme.surface)
        )
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }

    private var agents: some View {
        VStack(spacing: 0) {
            ForEach(displayedAgents, id: \.id) { snapshot in
                VStack(alignment: .leading, spacing: 4) {
                    Button { openProvider(snapshot.providerID) } label: {
                        VStack(alignment: .leading, spacing: PadzySpace.xs) {
                            // Only the primary line determines the disclosure's centre.
                            HStack(spacing: PadzySpace.s) {
                                providerRow(snapshot)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(PadzyTheme.ink3)
                                    .accessibilityHidden(true)
                            }
                            Group {
                                if let caption = providerCaption(snapshot) {
                                    Text(caption)
                                        .font(.sans(size: 12))
                                        .foregroundColor(PadzyTheme.ink3)
                                }
                                if let warning = providerRunOutWarning(snapshot) {
                                    Text("\(snapshot.displayName): \(warning)")
                                        .font(.sans(size: 12))
                                        .foregroundColor(PadzyTheme.ink2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.leading, providerContentInset)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardActivation { openProvider(snapshot.providerID) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(snapshot.displayName)
                    .accessibilityValue(rowAccessibilityValue(snapshot))
                    .accessibilityHint("Opens \(snapshot.displayName) in the dashboard")
                    if let status = statusLine(for: snapshot) {
                        statusRow(status, provider: snapshot)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
            }
            if agentMetric == .quota && quotaHiddenCount > 0 {
                quotaDisclosure
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
            }
        }
        .padding(8)
    }

    /// Same native disclosure as “Show 2 more” above: Tab focus and Space activation.
    private var quotaDisclosure: some View {
        Button {
            withAnimation(reduceMotion ? nil : PadzyMotion.quick) { quotaExpanded.toggle() }
        } label: {
            HStack(spacing: 5) {
                Text(quotaExpanded ? "Hide the rest" : "Show \(quotaHiddenCount) more")
                    .font(.sans(size: 12, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(quotaExpanded ? 180 : 0))
                    .accessibilityHidden(true)
            }
            .foregroundColor(PadzyTheme.ink2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(quotaExpanded ? "Hide the rest" : "Show \(quotaHiddenCount) more")
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func providerRow(_ snapshot: ProviderSnapshot) -> some View {
        switch agentMetric {
        case .tokens:
            tokenRow(snapshot)
        case .quota:
            if tightestUtil(snapshot.providerID) != nil {
                quotaRow(snapshot)
            } else {
                nameOnlyRow(snapshot)
            }
        }
    }

    private func providerCaption(_ snapshot: ProviderSnapshot) -> String? {
        switch agentMetric {
        case .tokens:
            return viewModel.todayIsUnknown ? nil : ConfidenceSource.caption(snapshot.todayUsage.confidence)
        case .quota:
            return tightestUtil(snapshot.providerID) == nil ? nil : quotaCaption(snapshot)
        }
    }

    /// Every visible provider that has no usable numbers yet carries a status line.
    private var failingRows: some View {
        VStack(spacing: 0) {
            ForEach(rowSnapshots, id: \.id) { snapshot in
                VStack(alignment: .leading, spacing: 4) {
                    nameOnlyRow(snapshot)
                    if let status = statusLine(for: snapshot) {
                        statusRow(status, provider: snapshot)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
            }
        }
        .padding(8)
    }

    private func tokenRow(_ snapshot: ProviderSnapshot) -> some View {
        // Same rule as the headline: an earlier day's saved total is not today's.
        let row = SavedAgeCopy.todayRow(
            name: snapshot.displayName, tokens: snapshot.todayUsage.totalTokens,
            todayIsUnknown: viewModel.todayIsUnknown
        )
        return HStack(spacing: ProviderRowLayout.tokenGap) {
            ProviderIcon(provider: snapshot.providerID, size: ProviderRowLayout.tokenIconSize)
                .accessibilityHidden(true)
            Text(snapshot.displayName)
                .font(.sans(size: 12.5))
                .foregroundColor(PadzyTheme.ink2)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text(row.value)
                .font(.mono(size: 13.5))
                .monospacedDigit()
                .foregroundColor(numberInk)
                .rollingNumber(
                    viewModel.todayIsUnknown ? nil : snapshot.todayUsage.totalTokens.map(Double.init),
                    reduceMotion: reduceMotion
                )
        }
        .frame(minHeight: ProviderRowLayout.minHeight)
    }

    /// Quota mode: glyph + a threshold-coloured fill bar + reset countdown — no
    /// name or number, the bar itself is the reading (user request). The fill is
    /// the agent's identity colour until it gets tight: bright orange at ≥80%,
    /// red at ≥90%. The fill animates 0→value on switch, and a red pace notch marks
    /// where this window stood one period ago (from the quota series) so the user
    /// reads ahead/behind vs last time — no notch when there is no prior baseline.
    private func quotaRow(_ snapshot: ProviderSnapshot) -> some View {
        let util = tightestUtil(snapshot.providerID)
        let pct = util?.usedPercent ?? 0
        let pace = util.flatMap { viewModel.pace(for: $0) }
        return HStack(spacing: ProviderRowLayout.quotaGap) {
            ProviderIcon(provider: snapshot.providerID, size: ProviderRowLayout.quotaIconSize)
                .frame(width: ProviderRowLayout.quotaSlotWidth)
            MenuQuotaBar(
                pct: pct,
                fillColor: quotaBarColor(pct, tint: AgentTint.color(snapshot.providerID)),
                baseline: baseline(for: util),
                elapsedPercent: pace?.elapsedPercent,
                reduceMotion: reduceMotion
            )
            .frame(maxWidth: .infinity)
            PaceMark(pace: pace)
            // ink3, not ink4: the countdown is a number and stays readable (4.5:1) when stale.
            Text(resetText(util?.resetAt))
                .font(.mono(size: 10.5))
                .monospacedDigit()
                .foregroundColor(freshness.isStale ? PadzyTheme.staleInk : PadzyTheme.ink3)
                .frame(width: 66, alignment: .trailing)
        }
        // Retain the old 18pt row when its artwork shrinks to 12pt, so changing
        // Tokens/Quota does not resize the popover.
        .frame(minHeight: ProviderRowLayout.minHeight)
    }

    /// Restore only a usable projection that runs out before this window resets.
    /// The shared formatter owns the time, lead and five-minute rounding.
    private func providerRunOutWarning(_ snapshot: ProviderSnapshot) -> String? {
        guard agentMetric == .quota,
              let util = tightestUtil(snapshot.providerID),
              let pace = viewModel.pace(for: util), pace.state == .ahead,
              case .runsOut(let runsOutAt) = pace.forecast,
              let resetAt = util.resetAt, runsOutAt < resetAt else { return nil }
        return PaceCopy.forecast(pace, resetAt: resetAt, now: clock)
    }

    private func quotaCaption(_ snapshot: ProviderSnapshot) -> String? {
        guard let util = tightestUtil(snapshot.providerID) else { return nil }
        return ConfidenceSource.quotaCaption(
            util.confidence, observedAt: util.observedAt, now: Date(),
            refreshWindow: SavedAgeCopy.refreshWindow(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        )
    }

    private func rowAccessibilityValue(_ snapshot: ProviderSnapshot) -> String {
        let base: String
        switch agentMetric {
        case .tokens:
            base = viewModel.todayIsUnknown ? "today's tokens not known yet"
                : snapshot.todayUsage.totalTokens.map { "\(TokenFormatter.format($0)) tokens today" }
                    ?? "no token count today"
        case .quota:
            guard let util = tightestUtil(snapshot.providerID) else { return "No live quota reading" }
            let caption = quotaCaption(snapshot)
            base = quotaRowAccessibilityLabel(
                util: util, pct: util.usedPercent, pace: viewModel.pace(for: util)
            ) + (caption.map { ". \($0)" } ?? "")
        }
        let warning = providerRunOutWarning(snapshot)
        return base + (warning.map { ". \($0)" } ?? "")
    }

    private func quotaRowAccessibilityLabel(
        util: Utilization?, pct: Double, pace: QuotaPace?
    ) -> String {
        var base = "\(Int((100 - pct).rounded())) percent left, "
            + "resets in \(resetText(util?.resetAt))"
        if let pace { base += ". \(PaceCopy.accessibility(pace))" }
        guard let prior = baseline(for: util) else { return base }
        return base + ", last period: \(Int((100 - prior).rounded())) percent left"
    }

    private func quotaBarColor(_ pct: Double, tint: Color) -> Color {
        if pct >= 90 { return PadzyTheme.danger }
        if pct >= 80 { return Color(hex: "F5872E") }
        return tint
    }

    /// The previous-period used% for a window (nil = no baseline → no notch). Keyed
    /// by provider+window from the async series load in `loadPaceBaselines`.
    private func baseline(for util: Utilization?) -> Double? {
        guard let util else { return nil }
        return paceBaselines["\(util.providerID.rawValue)_\(util.window.rawValue)"]
    }

    /// Previous-period used% per provider+window, loaded from the persisted quota
    /// series. Empty until the first load; a provider stays absent (→ no notch) when
    /// the series does not reach back ~one window ago, so a fresh install never shows
    /// a fabricated baseline.
    @State private var paceBaselines: [String: Double] = [:]

    /// For each displayed provider's tightest window, find the sample nearest to one
    /// window-duration ago (the "same point last period"). Requires the sample land
    /// within ±half a window of that instant, else there is no honest baseline.
    private func loadPaceBaselines() async {
        #if DEBUG
        if DemoFixture.isActive { paceBaselines = DemoFixture.paceBaselines; return }
        #endif
        var result: [String: Double] = [:]
        let referenceNow = Date()
        for snapshot in activeSnapshots {
            guard let util = tightestUtil(snapshot.providerID),
                  let duration = MaxxerMath.canonicalWindowDuration(for: util.window) else { continue }
            let target = referenceNow.addingTimeInterval(-duration)
            let samples = await QuotaSeriesStore.shared.samples(for: util.providerID, windowType: util.window)
            let nearest = samples.min {
                abs($0.sampledAt.timeIntervalSince(target)) < abs($1.sampledAt.timeIntervalSince(target))
            }
            if let nearest, abs(nearest.sampledAt.timeIntervalSince(target)) <= duration / 2 {
                result["\(util.providerID.rawValue)_\(util.window.rawValue)"] = nearest.usedPercent
            }
        }
        paceBaselines = result
    }

    private func tightestUtil(_ id: ProviderID) -> Utilization? {
        viewModel.gaugeUtilizations.filter { $0.providerID == id }.max { $0.usedPercent < $1.usedPercent }
    }

    /// With no gauge, keep the provider mark; Quota names remain in the spoken label.
    private func nameOnlyRow(_ snapshot: ProviderSnapshot) -> some View {
        HStack(spacing: agentMetric == .quota ? ProviderRowLayout.quotaGap : ProviderRowLayout.tokenGap) {
            ProviderIcon(
                provider: snapshot.providerID,
                size: agentMetric == .quota ? ProviderRowLayout.quotaIconSize : ProviderRowLayout.tokenIconSize
            )
                .frame(width: ProviderIcon.slotWidth)
                .accessibilityHidden(true)
            if agentMetric == .tokens {
                Text(snapshot.displayName)
                    .font(.sans(size: 12.5))
                    .foregroundColor(PadzyTheme.ink2)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: ProviderRowLayout.minHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(snapshot.displayName)
    }

    /// The provider's one status line, in words (it reads the same with colour removed), and
    /// the action that clears it. Indented to the same content edge as the row above it.
    private func statusRow(_ status: ProviderStatusLine, provider snapshot: ProviderSnapshot) -> some View {
        HStack(spacing: 8) {
            Text(status.text)
                .font(.sans(size: 12.5))
                .foregroundColor(PadzyTheme.ink2)
                // The wording is the state (#96): wrap rather than cut the provider's name
                // when "Retrying…" takes the room.
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if let action = status.action {
                let retrying = action == .retry && viewModel.isLoading
                Button(retrying ? "Retrying…" : action.title) { perform(action, for: snapshot.providerID) }
                    .buttonStyle(.plain)
                    .font(.sans(size: 12.5, weight: .semibold))
                    .foregroundColor(PadzyTheme.ink)
                    .fixedSize()
                    .disabled(retrying)
                    .accessibilityLabel("\(action.title) for \(snapshot.displayName)")
            }
        }
        .padding(.leading, providerContentInset)
        .accessibilityElement(children: .contain)
    }

    private func perform(_ action: ProviderStatusLine.Action, for providerID: ProviderID) {
        switch action {
        case .retry:
            Task { await viewModel.refresh() }
        case .openSetup:
            dismissPopover()
            openWindow(id: DashboardWindow.id)
            viewModel.openSetup(for: providerID)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Compact reset countdown ("4d 9h" / "2h 41m" / "41m") — no ticking seconds,
    /// so a static popover render doesn't read as a frozen clock.
    private func resetText(_ resetAt: Date?) -> String {
        guard let resetAt else { return "—" }
        let seconds = Int(resetAt.timeIntervalSince(Date()))
        guard seconds > 0 else { return "now" }
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    private func openProvider(_ providerID: ProviderID) {
        openDashboard()
        DashboardNavigator.shared.open(providerID, viewModel: viewModel)
    }

    private func openDashboard() {
        dismissPopover()
        openWindow(id: DashboardWindow.id)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The burn strip's click: the dashboard, on the Burn tab.
    private func openBurn() {
        dismissPopover()
        openWindow(id: DashboardWindow.id)
        DashboardNavigator.shared.select(.burn, viewModel: viewModel)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Button(action: openDashboard) {
                Text("Open Dashboard")
                    .font(.sans(size: 12.5, weight: .semibold))
                    .foregroundColor(PadzyTheme.ground)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous)
                            .fill(PadzyTheme.accent)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardActivation(action: openDashboard)
            .accessibilityValue("Opens the dashboard")

            Button(action: {
                dismissPopover()
                NSApp.terminate(nil)
            }) {
                Text("Quit ⌘Q")
                    .font(.sans(size: 12))
                    .foregroundColor(PadzyTheme.ink3)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q")
            .accessibilityLabel("Quit Tokei")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: Building blocks

    private func stateSection<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
    }
}

/// The menu-bar quota fill bar: a muted track with a threshold-coloured fill that
/// animates 0→value on appear (final state only under Reduce Motion), plus an
/// optional red pace notch marking where this window stood one period ago. The notch
/// is 10pt tall over the 6pt track so its nubs stay visible even when they sit over
/// the fill, and it never renders when there is no prior baseline.
private struct MenuQuotaBar: View {
    let pct: Double
    let fillColor: Color
    /// Previous-period used% (0…100); `nil` = no baseline → no notch.
    let baseline: Double?
    /// Share of the window that has passed (0…100); `nil` = no honest pace → no tick.
    let elapsedPercent: Double?
    let reduceMotion: Bool

    @State private var filled = false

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
                    let x = geo.size.width * CGFloat(max(0, min(100, baseline)) / 100.0)
                    Rectangle()
                        .fill(PadzyTheme.danger)
                        .frame(width: 2, height: 10)
                        .offset(x: min(max(0, x - 1), geo.size.width - 2))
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
            if reduceMotion { filled = true }
            else { withAnimation(PadzyMotion.settle) { filled = true } }
        }
    }
}

// MARK: - Previews

@MainActor
private func popoverVM() -> DashboardViewModel {
    for id in ProviderID.allCases { ProviderVisibility.setHidden(false, for: id) }
    let vm = DashboardViewModel()
    vm.lastSyncedAt = Date()
    let today = DateHelpers.startOfToday()
    let calendar = Calendar.current
    var totals: [Date: Int] = [:]
    let values = [4_200_000, 9_800_000, 7_400_000, 15_200_000, 11_100_000, 18_600_000, 12_500_000]
    for (i, v) in values.enumerated() {
        if let day = calendar.date(byAdding: .day, value: -(values.count - 1 - i), to: today) {
            totals[day] = v
        }
    }
    vm.snapshots = [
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
        ),
    ]
    return vm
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
    let vm = DashboardViewModel()
    return MenuBarView().environmentObject(vm)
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
// swiftlint:enable file_length type_body_length
