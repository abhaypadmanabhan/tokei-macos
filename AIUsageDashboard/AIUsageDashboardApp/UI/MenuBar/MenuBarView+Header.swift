import SwiftUI
import AIUsageDashboardCore

extension MenuBarView {
    // MARK: Hero

    func observeRefreshProgress() {
        guard onScreen else { return }
        clock = Date()
        refreshFeedback.observe(updating: viewModel.isLoading,
            refreshingAfterUpdate: popoverRefreshingAfterUpdate(cacheUpgrade.isRefreshing), now: clock)
    }

    var hero: some View {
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

    var compactStatusHeader: some View {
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

    var summary: some View {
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
    var burnBadge: some View {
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

    func openProvider(_ providerID: ProviderID) {
        openDashboard()
        DashboardNavigator.shared.open(providerID, viewModel: viewModel)
    }

    func openDashboard() {
        dismissPopover()
        openWindow(id: DashboardWindow.id)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The burn strip's click: the dashboard, on the Burn tab.
    func openBurn() {
        dismissPopover()
        openWindow(id: DashboardWindow.id)
        DashboardNavigator.shared.select(.burn, viewModel: viewModel)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Footer

    var footer: some View {
        HStack(spacing: 10) {
            Button(action: openDashboard) {
                Text("Open Dashboard")
                    .font(.sans(size: 12.5, weight: .semibold))
                    .foregroundColor(PadzyTheme.ink2)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardActivation(action: openDashboard)
            .accessibilityValue("Opens the dashboard")

            Spacer(minLength: 8)
            Button {
                dismissPopover()
                NSApp.terminate(nil)
            } label: {
                Text("Quit ⌘Q")
                    .font(.sans(size: 12))
                    .foregroundColor(PadzyTheme.ink3)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q")
            .accessibilityLabel("Quit Tokei")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: Building blocks

    func stateSection<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
    }
}
