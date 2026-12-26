import SwiftUI
import AIUsageDashboardCore

extension MenuBarView {
    // MARK: Metric toggle + top agents

    /// Segmented Tokens / Quota control — swaps what the mini-list ranks and shows,
    /// so agent quotas are one glance away without opening the app.
    var metricToggle: some View {
        HStack(spacing: 8) {
            metricSegments
            Spacer(minLength: 0)
            Text(freshness.rowLabel)
                .font(.mono(size: 11.5))
                .foregroundColor(freshness.isStale ? PadzyTheme.staleInk : PadzyTheme.ink3)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .trailing)
                // Reserve two full mono lines even when the current label is short.
                .frame(height: 36)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private var metricSegments: some View {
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
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous)
                .fill(PadzyTheme.surface)
        )
        .fixedSize()
    }

    var agents: some View {
        VStack(spacing: 0) {
            ForEach(displayedAgents, id: \.id) { snapshot in
                if let status = statusLine(for: snapshot) {
                    statusRow(status, provider: snapshot)
                        .padding(.vertical, 5)
                } else {
                    Button { openProvider(snapshot.providerID) } label: {
                        HStack(spacing: 4) {
                            providerRow(snapshot)
                            if let warning = providerRunOutWarning(snapshot) {
                                Text(compactRunOut(snapshot))
                                    .font(.sans(size: 10))
                                    .foregroundColor(PadzyTheme.ink2)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .frame(width: 66, alignment: .trailing)
                                    .help(warning)
                            }
                        }
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardActivation { openProvider(snapshot.providerID) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(snapshot.displayName)
                    .accessibilityValue(rowAccessibilityValue(snapshot))
                    .help(rowAccessibilityValue(snapshot))
                    .accessibilityHint("Opens \(snapshot.displayName) in the dashboard")
                }
            }
            if agentMetric == .quota && quotaHiddenCount > 0 {
                quotaDisclosure
                    .padding(.vertical, 4)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    func compactRunOut(_ snapshot: ProviderSnapshot) -> String {
        guard let util = tightestUtil(snapshot.providerID),
              let pace = viewModel.pace(for: util), case .runsOut(let date) = pace.forecast else { return "" }
        return "out " + date.formatted(.dateTime.weekday(.abbreviated))
    }

    /// Same native disclosure as “Show 2 more” above: Tab focus and Space activation.
    var quotaDisclosure: some View {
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
    func providerRow(_ snapshot: ProviderSnapshot) -> some View {
        switch agentMetric {
        case .tokens:
            tokenRow(snapshot)
        case .quota:
            if tightestUtil(snapshot.providerID) != nil {
                quotaRow(snapshot, showReset: providerRunOutWarning(snapshot) == nil)
            } else {
                nameOnlyRow(snapshot)
            }
        }
    }

    /// Every visible provider that has no usable numbers yet carries a status line.
    var failingRows: some View {
        VStack(spacing: 0) {
            ForEach(rowSnapshots, id: \.id) { snapshot in
                if let status = statusLine(for: snapshot) {
                    statusRow(status, provider: snapshot)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                }
            }
        }
        .padding(8)
    }

    func tokenRow(_ snapshot: ProviderSnapshot) -> some View {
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

    /// Quota mode: provider name, threshold-coloured fill bar and reset countdown.
    /// A projected run-out replaces the countdown beside this row. The fill is
    /// the agent's identity colour until it gets tight: bright orange at ≥80%,
    /// red at ≥90%. The fill animates 0→value on switch, and a red pace notch marks
    /// where this window stood one period ago (from the quota series) so the user
    /// reads ahead/behind vs last time — no notch when there is no prior baseline.
    func quotaRow(_ snapshot: ProviderSnapshot, showReset: Bool = true) -> some View {
        let util = tightestUtil(snapshot.providerID)
        let pct = util?.usedPercent ?? 0
        let pace = util.flatMap { viewModel.pace(for: $0) }
        return HStack(spacing: ProviderRowLayout.quotaGap) {
            ProviderIcon(provider: snapshot.providerID, size: ProviderRowLayout.quotaIconSize)
                .frame(width: ProviderRowLayout.quotaSlotWidth)
            Text(snapshot.displayName)
                .font(.sans(size: 12.5))
                .foregroundColor(PadzyTheme.ink2)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 76, alignment: .leading)
            MenuQuotaBar(
                pct: pct,
                fillColor: quotaBarColor(pct, tint: AgentTint.color(snapshot.providerID)),
                baseline: baseline(for: util),
                elapsedPercent: pace?.elapsedPercent,
                reduceMotion: reduceMotion
            )
            .frame(maxWidth: .infinity)
            if showReset {
                Text(resetText(util?.resetAt))
                    .font(.mono(size: 10.5))
                    .monospacedDigit()
                    .foregroundColor(freshness.isStale ? PadzyTheme.staleInk : PadzyTheme.ink3)
                    .frame(width: 66, alignment: .trailing)
            }
        }
        // Retain the old 18pt row when its artwork shrinks to 12pt, so changing
        // Tokens/Quota does not resize the popover.
        .frame(minHeight: ProviderRowLayout.minHeight)
    }

}
