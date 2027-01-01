import SwiftUI
import AIUsageDashboardCore

/// Menu-bar popover (WP-5 rebuild to the "Tokei Dashboard" mockup, outline
/// L566-606): one cohesive panel — TOKENS·TODAY hero with Δ, a plan-value +
/// routing quota reading, the four busiest agents, and the two primary actions
/// (Open Tokei / Quit). Dense tier, all real published snapshot/scorecard state,
/// honest "—" whenever a baseline is missing. The compact status-bar label
/// (`MenuBarLabel`) and `MaxxerMath` are untouched (Round-2 contract).
struct MenuBarView: View {
    @EnvironmentObject var viewModel: DashboardViewModel
    @ObservedObject var cacheUpgrade = ParseCacheUpgradeState.shared
    @Environment(BurnBoard.self) var burnBoard
    /// True only while the panel is open. A celebration plays (and is used up) only where a
    /// person can see it, never in a closed panel whose view SwiftUI kept alive.
    @State var onScreen = false
    @State var refreshFeedback = PopoverRefreshFeedback()
    @State var loginItem = LoginItemModel.live()
    @State var notificationAuthorization = NotificationAuthorizationModel.live()
    @AppStorage(MorningBriefing.enabledKey) var briefingEnabled = true
    @AppStorage(NotificationEngine.notificationsEnabledKey) var notificationsEnabled = true
    @Environment(\.openWindow) var openWindow
    @Environment(\.dismiss) var dismiss
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    // MARK: Derived state

    /// Visible + available providers with a snapshot, in canonical order.
    var activeSnapshots: [ProviderSnapshot] {
        ProviderID.allCases.compactMap { providerID -> ProviderSnapshot? in
            guard !ProviderVisibility.isHidden(providerID),
                  viewModel.isAvailable(providerID),
                  let snapshot = viewModel.snapshot(for: providerID) else { return nil }
            return snapshot
        }
    }

    /// A thrown sync keeps its failure row even without a saved reading. An uninstalled
    /// provider has neither data nor a status line, so it leaves the empty state alone.
    var rowSnapshots: [ProviderSnapshot] {
        ProviderID.allCases.compactMap { providerID -> ProviderSnapshot? in
            guard !ProviderVisibility.isHidden(providerID),
                  let snapshot = viewModel.snapshot(for: providerID),
                  viewModel.isAvailable(providerID) || statusLine(for: snapshot) != nil else { return nil }
            return snapshot
        }
    }

    /// Plan-value scorecard over the visible providers (same engine as the Value
    /// tab). Reads plan costs from `.standard` like every other surface.
    var scorecard: MaxxerScorecard {
        MaxxerValueEngine.scorecard(
            snapshots: activeSnapshots,
            planCosts: MaxxerPlanCostStore(),
            now: Date()
        )
    }

    /// What the per-agent mini-list shows — flipped by the segmented control so the
    /// user can glance at either today's tokens or each agent's tightest quota.
    enum AgentMetric: String, CaseIterable { case tokens = "Tokens", quota = "Quota" }
    @State var agentMetric: AgentMetric = .tokens
    @State var quotaExpanded = false
    /// Previous-period used% per provider+window, loaded from the persisted quota
    /// series. Empty until the first load; a provider stays absent (→ no notch) when
    /// the series does not reach back ~one window ago, so a fresh install never shows
    /// a fabricated baseline.
    @State var paceBaselines: [String: Double] = [:]

    enum ProviderRowLayout {
        static let tokenIconSize: CGFloat = 16
        static let tokenGap: CGFloat = 9
        static let quotaIconSize: CGFloat = 16
        static let quotaSlotWidth = ProviderIcon.slotWidth
        static let quotaGap = PadzySpace.s
        static let minHeight: CGFloat = 18
    }

    /// The agent's tightest live-quota window %, or `nil` when it exposes none.
    func tightestPercent(_ id: ProviderID) -> Double? {
        viewModel.gaugeUtilizations.filter { $0.providerID == id }.map(\.usedPercent).max()
    }

    /// Rank once by the selected metric; Quota includes unreadable providers after gauges.
    var rankedAgents: [ProviderSnapshot] {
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
    var collapsedQuotaAgents: [ProviderSnapshot] {
        let attention = rankedAgents.filter {
            statusLine(for: $0) != nil || providerRunOutWarning($0) != nil
        }.count
        var remaining = max(0, 4 - attention)
        return rankedAgents.filter { snapshot in
            if statusLine(for: snapshot) != nil || providerRunOutWarning(snapshot) != nil { return true }
            guard remaining > 0 else { return false }
            remaining -= 1
            return true
        }
    }

    var quotaHiddenCount: Int { rankedAgents.count - collapsedQuotaAgents.count }

    var displayedAgents: [ProviderSnapshot] {
        if agentMetric == .quota {
            return quotaExpanded ? rankedAgents : collapsedQuotaAgents
        }
        let failures = rankedAgents.filter { statusLine(for: $0) != nil }.count
        return StatusRows.keepingFailures(rankedAgents, limit: max(0, 4 - failures)) { statusLine(for: $0) != nil }
    }

    // MARK: Freshness and provider status (issue #96)

    var freshness: PopoverFreshness {
        PopoverFreshness(viewModel: viewModel, now: clock, lowPower: lowPowerMode,
            refreshingAfterUpdate: popoverRefreshingAfterUpdate(cacheUpgrade.isRefreshing),
            completedAt: refreshFeedback.completedAt)
    }

    var lowPowerMode: Bool {
        #if DEBUG
        if DemoFixture.isActive, let value = UserDefaults.standard.string(forKey: "TokeiProofLowPower") {
            return value == "YES"
        }
        #endif
        return ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// Ticks every 15 s while the panel is open, so staleness and "Updated …" age on screen.
    @State var clock = Date()

    var numberInk: Color { freshness.isStale ? PadzyTheme.staleInk : PadzyTheme.ink }

    /// Keep the quota summary intact; Start and plan value share a second compact row.
    @ViewBuilder
    var compactActionLine: some View {
        let suggestion = viewModel.routeSuggestion
        let route = suggestion.compactSummary
        // The published sentence is already computed off the main actor. Reuse its
        // formatted dollar token, preserving the same rounding and coverage.
        let dollars = viewModel.unusedPaidPlansSentence?
            .split(separator: " ").first { $0.hasPrefix("$") }.map(String.init)
        if route != nil || dollars != nil {
            VStack(alignment: .leading, spacing: 5) {
                if let route {
                    Button(action: openOverview) {
                        HStack(spacing: 4) {
                            Text("Next")
                                .font(.sans(size: 12))
                                .foregroundColor(PadzyTheme.ink3)
                                .fixedSize()
                            ProviderIcon(provider: route.provider, size: 16)
                                .fixedSize()
                            Text(route.name)
                                .font(.sans(size: 12.5, weight: .medium))
                                .foregroundColor(PadzyTheme.ink)
                                .truncationMode(.tail)
                                .frame(minWidth: 0, alignment: .leading)
                            Text(route.remaining)
                                .font(.mono(size: 12.5))
                                .foregroundColor(PadzyTheme.ink2)
                                .fixedSize()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardActivation(action: openOverview)
                    .help(suggestion.spoken)
                    .accessibilityLabel(suggestion.spoken)
                }
                HStack(spacing: 8) {
                    RouteStartButton(suggestion: suggestion)
                    Spacer(minLength: 0)
                    if let dollars {
                        HStack(spacing: 4) {
                            Text(dollars)
                                .font(.mono(size: 12.5))
                                .foregroundColor(PadzyTheme.warn)
                            Text("unused")
                                .font(.sans(size: 12))
                                .foregroundColor(PadzyTheme.ink3)
                        }
                        .fixedSize()
                        .help(viewModel.unusedPaidPlansSentence ?? "")
                        .accessibilityLabel(viewModel.unusedPaidPlansSentence ?? "")
                    }
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            HairlineDivider()
        }
    }

    func openOverview() {
        dismissPopover()
        openWindow(id: DashboardWindow.id)
        DashboardNavigator.shared.select(.overview, viewModel: viewModel)
        NSApp.activate(ignoringOtherApps: true)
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
                compactActionLine
                briefingLoginLine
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
            loginItem.refresh()
            refreshFeedback = PopoverRefreshFeedback()
            observeRefreshProgress()
            #if DEBUG
            if ProofRoute.wantsPopoverQuota { agentMetric = .quota }
            #endif
        }
        .onDisappear { onScreen = false }
        .task { await notificationAuthorization.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
            Task { await notificationAuthorization.refresh() }
        }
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

}

extension MenuBarView {
    /// Closes the `MenuBarExtra(.window)` popover before any action that moves
    /// focus elsewhere (open dashboard, quit). `@Environment(\.dismiss)` alone is
    /// unreliable for menu-bar panels across macOS versions, so ALSO locate the
    /// panel in `NSApp.windows` and order it out directly. Matched by class name
    /// ("MenuBarExtraWindow" panel) — never the status-item window
    /// (NSStatusBarWindow) or the dashboard window, so a wrong match can't nuke
    /// the menu-bar item itself.
    func dismissPopover() {
        dismiss()
        for window in NSApp.windows where window.isVisible {
            if window.identifier?.rawValue == "dashboard-window" { continue }
            let className = String(describing: type(of: window))
            if className.contains("MenuBarExtra") {
                window.close()
            }
        }
    }

    func statusLine(for snapshot: ProviderSnapshot) -> ProviderStatusLine? {
        ProviderStatusLine.line(for: snapshot, now: clock)
    }
}
