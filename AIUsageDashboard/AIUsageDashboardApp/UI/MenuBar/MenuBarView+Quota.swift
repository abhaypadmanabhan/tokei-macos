import SwiftUI
import AIUsageDashboardCore

extension MenuBarView {
    /// Restore only a usable projection that runs out before this window resets.
    /// The shared formatter owns the time, lead and five-minute rounding.
    func providerRunOutWarning(_ snapshot: ProviderSnapshot) -> String? {
        guard agentMetric == .quota,
              let util = tightestUtil(snapshot.providerID),
              let pace = viewModel.pace(for: util), pace.state == .ahead,
              case .runsOut(let runsOutAt) = pace.forecast,
              let resetAt = util.resetAt, runsOutAt < resetAt else { return nil }
        return PaceCopy.forecast(pace, resetAt: resetAt, now: clock)
    }

    func quotaCaption(_ snapshot: ProviderSnapshot) -> String? {
        guard let util = tightestUtil(snapshot.providerID) else { return nil }
        return ConfidenceSource.quotaCaption(
            util.confidence, observedAt: util.observedAt, now: Date(),
            refreshWindow: SavedAgeCopy.refreshWindow(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        )
    }

    func rowAccessibilityValue(_ snapshot: ProviderSnapshot) -> String {
        let base: String
        switch agentMetric {
        case .tokens:
            base = viewModel.todayIsUnknown ? "today's tokens not known yet"
                : snapshot.todayUsage.totalTokens.map { "\(TokenFormatter.format($0)) tokens today" }
                    ?? "no token count today"
            if !viewModel.todayIsUnknown, snapshot.todayUsage.totalTokens != nil,
               let confidence = ConfidenceSource.caption(snapshot.todayUsage.confidence) {
                return base + ". " + confidence
            }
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

    func quotaRowAccessibilityLabel(
        util: Utilization?, pct: Double, pace: QuotaPace?
    ) -> String {
        var base = "\(Int((100 - pct).rounded())) percent left, "
            + "resets in \(resetText(util?.resetAt))"
        if let pace { base += ". \(PaceCopy.accessibility(pace))" }
        guard let prior = baseline(for: util) else { return base }
        return base + ", last period: \(Int((100 - prior).rounded())) percent left"
    }

    func quotaBarColor(_ pct: Double, tint: Color) -> Color {
        if pct >= 90 { return PadzyTheme.danger }
        if pct >= 80 { return Color(hex: "F5872E") }
        return tint
    }

    /// The previous-period used% for a window (nil = no baseline → no notch). Keyed
    /// by provider+window from the async series load in `loadPaceBaselines`.
    func baseline(for util: Utilization?) -> Double? {
        guard let util else { return nil }
        return paceBaselines["\(util.providerID.rawValue)_\(util.window.rawValue)"]
    }

    /// For each displayed provider's tightest window, find the sample nearest to one
    /// window-duration ago (the "same point last period"). Requires the sample land
    /// within ±half a window of that instant, else there is no honest baseline.
    func loadPaceBaselines() async {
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

    func tightestUtil(_ id: ProviderID) -> Utilization? {
        viewModel.gaugeUtilizations.filter { $0.providerID == id }.max { $0.usedPercent < $1.usedPercent }
    }

    /// With no gauge, keep the provider mark; Quota names remain in the spoken label.
    func nameOnlyRow(_ snapshot: ProviderSnapshot) -> some View {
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
    func statusRow(_ status: ProviderStatusLine, provider snapshot: ProviderSnapshot) -> some View {
        HStack(spacing: 0) {
            Button { openProvider(snapshot.providerID) } label: {
                HStack(spacing: ProviderRowLayout.tokenGap) {
                    ProviderIcon(provider: snapshot.providerID, size: ProviderRowLayout.tokenIconSize)
                        .opacity(0.5)
                        .accessibilityHidden(true)
                    Text(snapshot.displayName)
                        .font(.sans(size: 12.5))
                        .foregroundColor(PadzyTheme.ink3)
                        .fixedSize()
                    Text(status.action == .retry ? "Couldn't reach" : status.text)
                        .font(.sans(size: 12))
                        .foregroundColor(PadzyTheme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: ProviderRowLayout.minHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardActivation { openProvider(snapshot.providerID) }
            .accessibilityLabel(snapshot.displayName)
            .accessibilityValue(status.text + ". " + rowAccessibilityValue(snapshot))
            .help(status.text + ". " + rowAccessibilityValue(snapshot))
            .accessibilityHint("Opens \(snapshot.displayName) in the dashboard")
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
        .accessibilityElement(children: .contain)
    }

    func perform(_ action: ProviderStatusLine.Action, for providerID: ProviderID) {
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
    func resetText(_ resetAt: Date?) -> String {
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

}
