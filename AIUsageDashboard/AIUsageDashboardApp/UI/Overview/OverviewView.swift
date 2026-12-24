import SwiftUI
import AIUsageDashboardCore

/// Show the selected measure beside the routing recommendation, then the trend or provider limits.
///
/// All analytics come from the frozen `DashboardViewModel` §4 surface
/// (`overviewTrend / providerSplit / overviewDelta / streak / dailyAverage /
/// utilization / heatmap(for:)`, ranged by `viewModel.range`), plus `MaxxerMath`
/// for the merged-today total and the tightest window. Every widget renders an
/// honest empty state when its source is absent, and unknowns read `—`, never `0`.
struct OverviewView: View {
    // Internal, not private, because `OverviewViewData.swift` holds this view's
    // derivation layer and Swift's `private` is file-scoped. Nothing outside
    // `OverviewView` and that file touches either.
    @EnvironmentObject var viewModel: DashboardViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var addProviderFocused: Bool

    /// A nonzero request reveals the routing section after a notification click.
    var routeRequest = 0
    var onRouteRequestHandled: (Int) -> Void = { _ in }

    /// Open a provider's drill-in (wired by `DashboardView` to `openProvider`).
    var onSelectProvider: (ProviderID) -> Void = { _ in }
    /// Open the `+` add-agent sheet (blank-canvas + AGENTS-row primary action).
    var onAddAgent: () -> Void = {}
    /// Open the Settings drawer (a quota row whose live quota is off).
    @State var claudeCapacityUsageEnabled: Bool?
    var onOpenSettings: () -> Void = {}
    /// Open the Value tab (the Cost lens's per-model breakdown).
    var onOpenValue: () -> Void = {}

    /// Usage vs Quota lens — local pane state, animated on change (reduce-motion safe).
    @State var metric: OverviewMetric = .usage

    // MARK: Body

    var body: some View {
        Group {
            // A failed sync replaces the screen only when there is nothing saved to show.
            if let error = viewModel.errorMessage, viewModel.snapshots.isEmpty {
                SurfaceStateView(
                    kind: .error(headline: "Sync failed", detail: error),
                    onRetry: { Task { await viewModel.refresh() } }
                )
            } else if visibleProviders.isEmpty || (quotaLensIsEmpty && !hasUsageData) {
                quotaEmptyState.padding(PadzySpace.xl)
            } else if viewModel.isLoading && viewModel.snapshots.isEmpty {
                SurfaceStateView(kind: .loading(message: "Reading local logs"))
            } else {
                content
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #if DEBUG
        .onAppear { if ProofRoute.wantsQuotaLens { metric = .quota } }
        .onReceive(NotificationCenter.default.publisher(for: ProofRoute.metricNotification)) { note in
            metric = OverviewMetric(rawValue: note.object as? String ?? "") ?? .usage
        }
        #endif
    }

    private var content: some View {
        GeometryReader { viewport in
            scrollingContent(viewport: viewport.size)
        }
    }

    /// The trend takes about a third of the visible height (200…380 pt), so a tall window
    /// gives the chart the room instead of leaving an empty band under short content.
    private func trendHeight(_ viewportHeight: CGFloat) -> CGFloat {
        min(380, max(200, viewportHeight * 0.34))
    }

    private func scrollingContent(viewport: CGSize) -> some View {
        let cost = metric == .cost ? viewModel.overviewCost : nil
        let summary = viewport.width >= 760
            ? AnyLayout(HStackLayout(alignment: .center, spacing: PadzySpace.xl))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: PadzySpace.l))
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: PadzySpace.xl) {
                    OverviewMetricSelector(metric: $metric)

                    // With no quota source anywhere the empty state is the whole lens: no route
                    // card and its own empty message under it.
                    if metric == .quota && quotaLensIsEmpty {
                        quotaEmptyState
                    } else {
                        summary {
                            hero(cost: cost)
                            routeSection
                                .padding(PadzySpace.l)
                                .background(PadzyTheme.accent.opacity(0.065), in: RoundedRectangle(cornerRadius: 16))
                                .id("notification-route")
                        }
                        .animation(reduceMotion ? nil : PadzyMotion.settle, value: metric)
                        mainChart(trendHeight: trendHeight(viewport.height), cost: cost)
                        capacitySection
                    }

                    switch metric {
                    case .usage: agentsSection(agentModels)
                    case .cost:
                        if let cost { agentsSection(costAgentModels(cost), linksToValue: true) }
                    case .quota: EmptyView()
                    }
                }
                .padding(PadzySpace.xl)
            }
            .task(id: routeRequest) {
                guard routeRequest > 0 else { return }
                metric = .usage
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo("notification-route", anchor: .top)
                onRouteRequestHandled(routeRequest)
            }
        }
    }

    // MARK: Hero

    private func hero(cost: CostSummary?) -> some View {
        let hasPressure = metric == .quota && viewModel.tightestAccountPressure != nil
        let number = heroNumber(cost: cost) + (hasPressure ? " used" : "")
        return VStack(alignment: .leading, spacing: PadzySpace.s) {
            Text(number)
                .font(.sans(size: 56, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(PadzyTheme.ink)
                .lineLimit(1)
                .lineSpacing(0)
                .minimumScaleFactor(0.4)
                .id(metric)
                .rollingNumber(heroNumericValue(cost: cost), reduceMotion: reduceMotion)
                .accessibilityLabel("\(metric.title), \(number)")

            Text(heroSubtitle(cost: cost))
                .font(.sans(size: 15))
                .foregroundColor(PadzyTheme.ink4)
                .fixedSize(horizontal: false, vertical: true)
                .rollingNumber(Double(activeInRange.count), reduceMotion: reduceMotion)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func deltaLine(_ delta: Double) -> some View {
        HStack(spacing: 6) {
            // Direction is carried by the arrow's form; both read in ink (the accent is for
            // state and the primary action, never a change in a number).
            Text(delta >= 0 ? "▲" : "▼")
                .font(.sans(size: 15))
                .foregroundColor(PadzyTheme.ink2)
            Text("\(String(format: "%.1f", abs(delta)))%")
                .font(.mono(size: 13.5, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(PadzyTheme.ink)
                .rollingNumber(abs(delta), reduceMotion: reduceMotion)
            Text(AnalyticsFormat.deltaCaption(viewModel.range))
                .font(.sans(size: 15))
                .foregroundColor(PadzyTheme.ink5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(delta >= 0 ? "up" : "down") \(String(format: "%.1f", abs(delta))) percent \(AnalyticsFormat.deltaCaption(viewModel.range))")
    }

    // MARK: Main chart / quota bars

    @ViewBuilder
    private func mainChart(trendHeight: CGFloat, cost: CostSummary?) -> some View {
        switch metric {
        case .usage:
            // D12: the delta belongs directly under the selected range's hero.
            if let delta = viewModel.overviewDelta { deltaLine(delta) }
            ProviderUsageChart(days: viewModel.overviewProviderTrend, providerName: displayName)
                .frame(height: trendHeight)
                .transition(.opacity)
        case .cost:
            if let cost {
                if let delta = cost.delta { deltaLine(delta) }
                // Whole cents, so the token chart draws dollars with the same curve and style.
                let priced = cost.trend.compactMap { point in
                    point.usd.map { (date: point.date, tokens: Int(($0 * 100).rounded())) }
                }
                LineTrendChart(
                    points: priced,
                    format: { MaxxerMath.formatUSD(Double($0) / 100) },
                    breaks: cost.trend.filter { $0.usd == nil }.map(\.date),
                    emptyText: AnalyticsFormat.costChartEmptyText(pricedDays: priced.count)
                )
                .frame(height: trendHeight)
                .transition(.opacity)
            }
        case .quota:
            quotaChart
        }
    }

    // MARK: Route

    /// "Send work here next": the same answer `get_route` gives an agent, on every lens.
    private var routeSection: some View {
        VStack(alignment: .leading, spacing: PadzySpace.m) {
            SectionHeading(RouteSuggestion.heading)
            RouteNextView(suggestion: viewModel.routeSuggestion)
            if let sentence = viewModel.unusedPaidPlansSentence {
                Text(sentence)
                    .font(.sans(size: 15))
                    .foregroundColor(PadzyTheme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(viewModel.overviewUnpricedPlans) { plan in
                Button { viewModel.openPlanCost(for: plan.providerID) } label: {
                    HStack(spacing: PadzySpace.s) {
                        Text(plan.text)
                            .foregroundColor(PadzyTheme.ink3)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text("Add price")
                            .foregroundColor(PadzyTheme.accent)
                    }
                    .font(.sans(size: 15))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(plan.text)
                .accessibilityHint("Opens this plan's monthly price in Settings")
            }
            ForEach(viewModel.overviewIdlePaidPlans) { plan in
                HStack(spacing: PadzySpace.s) {
                    ProviderIcon(provider: plan.providerID, size: 16)
                        .accessibilityHidden(true)
                    Text(plan.text)
                        .font(.sans(size: 15))
                        .foregroundColor(PadzyTheme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(plan.text)
            }
        }
    }

    // MARK: Agents

    /// Agents that used tokens in the range get a tile; the rest share one quiet line.
    private func agentsSection(_ models: [AgentCellModel], linksToValue: Bool = false) -> some View {
        // A Cost tile can exist for cache-read-only usage; never list that agent as quiet too.
        let quiet = quietInRange.filter { id in !models.contains { $0.providerID == id } }
        return VStack(alignment: .leading, spacing: PadzySpace.m) {
            HairlineDivider()
            SectionHeading("Agents \(AnalyticsFormat.rangePhrase(viewModel.range))")
            if models.isEmpty {
                Text("No agent used tokens in this range. Try 30D or 90D above.")
                    .font(.sans(size: 15))
                    .foregroundColor(PadzyTheme.ink3)
            } else {
                AgentGrid(models: models, onSelect: onSelectProvider)
            }
            if !quiet.isEmpty {
                QuietAgentsLine(
                    providers: quiet.map { (id: $0, name: displayName($0)) },
                    onSelect: onSelectProvider
                )
            }
            if linksToValue {
                Button("Per-model breakdown in Value →") { onOpenValue() }
                    .buttonStyle(.plain)
                    .font(.sans(size: 13, weight: .medium))
                    .foregroundColor(PadzyTheme.ink2)
                    .help("Open Value (⌘2)")
            }
        }
    }

    // MARK: Blank canvas

    /// Blank-canvas first-run state: no providers on the canvas yet. Leads with the
    /// `+` — the primary action — instead of a wall of empty provider rows.
    private var blankCanvas: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("No agents linked yet")
                .font(.sans(size: 17, weight: .semibold))
                .foregroundColor(PadzyTheme.ink)
            Text("Tokei tracks local AI-coding usage. Link a coding agent to start — detection reads only paths on your disk, nothing leaves your Mac.")
                .font(.sans(size: 15))
                .foregroundColor(PadzyTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            AddAgentButton { onAddAgent() }
                .padding(.top, 4)
            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: Quota empty state

extension OverviewView {
    /// No visible provider has a live quota source: one empty state and one action, no
    /// "—" hero and no bars (issue #96).
    var quotaEmptyState: some View {
        VStack(alignment: .leading, spacing: PadzySpace.m) {
            Text("No provider reports quota yet")
                .font(.sans(size: 18, weight: .semibold))
                .foregroundColor(PadzyTheme.ink)
            Text("Tokei counts tokens from local logs. Add a provider with a live quota source "
                 + "to see how much is left.")
                .font(.sans(size: 15))
                .foregroundColor(PadzyTheme.ink3)
                .fixedSize(horizontal: false, vertical: true)
            Button("Add a provider", action: onAddAgent)
                .buttonStyle(PrimaryButton(isFocused: addProviderFocused))
                .focused($addProviderFocused)
                .padding(.top, PadzySpace.xs)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, PadzySpace.l)
    }
}
// MARK: End quota empty state

extension OverviewView {
    private var quotaChart: some View {
        VStack(alignment: .leading, spacing: PadzySpace.l) {
            AgentQuotaBars(
                rows: quotaRows, onSelect: onSelectProvider, onOpenSettings: onOpenSettings,
                onRetry: { Task { await viewModel.refresh() } },
                onOpenSetup: { viewModel.openSetup(for: $0) },
                isRetrying: viewModel.isLoading
            )
            if SharedQuotaPool.disclosure(in: viewModel.snapshots) == SharedQuotaPool.unknownNotice {
                Text("Grok and Grok Build: " + SharedQuotaPool.unknownNotice)
                    .font(.sans(size: 13))
                    .foregroundColor(PadzyTheme.ink3)
            }
            if !noQuotaSourceProviders.isEmpty {
                QuietAgentsLine(
                    lead: "No live quota source, local logs only:",
                    providers: noQuotaSourceProviders.map { (id: $0, name: displayName($0)) },
                    onSelect: onSelectProvider
                )
            }
        }
        .transition(.opacity)
    }
}
