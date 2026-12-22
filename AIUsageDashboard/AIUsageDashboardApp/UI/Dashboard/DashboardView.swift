import SwiftUI
import AIUsageDashboardCore

struct DashboardView: View {
    @EnvironmentObject private var viewModel: DashboardViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    /// False when the app is idling in the menu bar; stops the status-dot pulse so
    /// its `repeatForever` animation isn't left churning on the retained window.
    @Environment(\.dashboardVisible) private var dashboardVisible

    /// The tab and drill-in on screen. Shared with the View and Go menus (⌘1 … ⌘4, ⌘[).
    @ObservedObject private var navigator = DashboardNavigator.shared

    private var section: AppSection { navigator.section }
    private var homeTab: DashboardTab { navigator.homeTab }

    /// Drives the `+` add-agent sheet, shared by Overview's blank-canvas call to
    /// action and the Settings pane.
    @State private var showingAddAgent = false

    /// First non-hidden provider in chip-strip order — the chip that down-arrow
    /// from a tab drills into, and the one left-arrow stops at.
    private var firstVisibleProvider: ProviderID? {
        ProviderID.allCases.first { !ProviderVisibility.isHidden($0) }
    }

    /// Advances selection, skipping hidden providers. Bounded by the provider
    /// count so an all-hidden state can never loop forever.
    private func selectNextVisible() {
        for _ in ProviderID.allCases {
            viewModel.selectNextProvider()
            if !ProviderVisibility.isHidden(viewModel.selectedProvider) { break }
        }
    }

    private func selectPreviousVisible() {
        for _ in ProviderID.allCases {
            viewModel.selectPreviousProvider()
            if !ProviderVisibility.isHidden(viewModel.selectedProvider) { break }
        }
    }

    var body: some View {
        ZStack {
            if dashboardVisible {
                shell

                // Settings drawer — driven directly by `viewModel.showingSettings`
                // (the gear toggles it; the menu-bar Settings action sets it true).
                if viewModel.showingSettings {
                    SettingsDrawer(onClose: { viewModel.showingSettings = false })
                    .zIndex(1)
                }

                // Add-agent drawer — driven by the shell's `showingAddAgent` flag,
                // shared by Overview's blank canvas and the Agents tab's + button.
                if showingAddAgent {
                    AddAgentDrawer(onClose: { showingAddAgent = false })
                        .zIndex(1)
                }
            } else {
                // Idling in the menu bar. The dashboard is a retained `Window` scene,
                // so its whole graph — charts, status strip, relative-time labels —
                // keeps re-rendering off screen and burns CPU for nothing. Collapse to
                // a static fill while hidden; the shell rebuilds the moment it's shown.
                PadzyTheme.ground
            }
        }
        .frame(minWidth: 640, minHeight: 480)
        .preferredColorScheme(.dark)
        .onAppear {
            let action = openWindow
            AppDelegate.shared?.openDashboard = { action(id: DashboardWindow.id) }
        }
        .onChange(of: navigator.notificationOverviewRequest) { _, _ in
            showingAddAgent = false
        }
        // Slide/fade the drawers in and out; static under Reduce Motion.
        .animation(reduceMotion ? nil : PadzyMotion.navigate, value: viewModel.showingSettings)
        .animation(reduceMotion ? nil : PadzyMotion.navigate, value: showingAddAgent)
    }

    /// The dashboard shell — tab bar, routed content, and the status strip.
    /// The Settings and Add-agent drawers overlay this in `body`.
    private var shell: some View {
        VStack(spacing: 0) {
            DashboardTabBar(
                activeTab: section.tab,
                isSettingsActive: viewModel.showingSettings,
                showsRangeSelector: section.usesTimeRange,
                range: $viewModel.range,
                onSelect: { select(tab: $0) },
                onOpenSettings: { viewModel.showingSettings.toggle() }
            )
            HairlineDivider()

            content
            DashboardStatusStrip()
        }
        .background(PadzyTheme.ground)
        .focusable()
        // Arrow semantics: horizontal moves along the current run — the tab strip on
        // a tab, or between providers while drilled into one. Down enters the first
        // provider's detail from a tab (the drill-in the mockup's agent grid will own
        // later); up leaves any drill-in for the tab that owns the content behind it.
        .onMoveCommand { direction in
            switch direction {
            case .left:
                if case .provider = section {
                    selectPreviousVisible()
                    openProvider(viewModel.selectedProvider)
                } else if let tab = section.tab, let previous = tab.previous {
                    select(tab: previous)
                }
            case .right:
                if case .provider = section {
                    selectNextVisible()
                    openProvider(viewModel.selectedProvider)
                } else if let tab = section.tab, let next = tab.next {
                    select(tab: next)
                }
            case .down:
                // From a tab, drop into the first provider's detail.
                if section.tab != nil, let first = firstVisibleProvider {
                    openProvider(first)
                }
            case .up:
                if section.isDrillIn { goBack() }
            @unknown default:
                break
            }
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: ProofRoute.popoverNotification)) { _ in
            openWindow(id: ProofRoute.popoverWindowID)
        }
        #endif
        .task {
            #if DEBUG
            if ProofRoute.wantsPopover { openWindow(id: ProofRoute.popoverWindowID) }
            #endif
            // Syncing itself starts at app launch (AppDelegate); opening the window refreshes.
            await viewModel.refresh()
        }
    }

    // MARK: Navigation

    private func select(tab: DashboardTab) {
        navigator.select(tab, viewModel: viewModel)
    }

    private func openProvider(_ providerID: ProviderID) {
        navigator.open(providerID, viewModel: viewModel)
    }

    /// Opens the Settings drawer (used by the Cursor "enable online" hand-off). The
    /// gear toggles the same flag; the × / scrim / Escape clear it.
    private func openSettings() {
        viewModel.showingSettings = true
    }

    /// Dismiss any drill-in back to the tab that owns the content behind it.
    private func goBack() {
        navigator.back(viewModel: viewModel)
    }

    // MARK: Content

    /// The tab pane always stays mounted; a drill-in renders opaquely over it and
    /// slides away on dismiss, which is what makes the chip strip read as a
    /// selector rather than as navigation to somewhere else.
    private var content: some View {
        ZStack(alignment: .topLeading) {
            // The new tab fades in on the navigation spring; the old one leaves at once, so a
            // switch never renders two heavy panes together.
            tabPane
                .id(homeTab)
                .transition(reduceMotion ? .identity : .asymmetric(insertion: .opacity, removal: .identity))
            if section.isDrillIn {
                VStack(spacing: 0) {
                    backBar
                    HairlineDivider()
                    drillInPane
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(PadzyTheme.ground)
                .transition(
                    reduceMotion
                        ? .identity
                        : .asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .opacity
                        )
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
    }

    @ViewBuilder
    private var tabPane: some View {
        switch homeTab {
        case .overview:
            OverviewView(
                routeRequest: navigator.notificationOverviewRequest,
                onRouteRequestHandled: navigator.handledNotificationOverview,
                onSelectProvider: { openProvider($0) },
                onAddAgent: { showingAddAgent = true },
                onOpenSettings: { openSettings() },
                onOpenValue: { navigator.select(.value, viewModel: viewModel) }
            )
        case .burn:
            BurnView(
                onOpenSettings: { openSettings() },
                onSelectProvider: { openProvider($0) },
                // Under an opaque drill-in or a drawer the pane is mounted but not seen.
                isExposed: !section.isDrillIn && !viewModel.showingSettings && !showingAddAgent
            )
        case .value:
            ValueView(
                onOpenPlanCosts: { openSettings() },
                onSelectProvider: { openProvider($0) }
            )
        case .agents:
            ConnectionsView(onAddAgent: { showingAddAgent = true })
        }
    }

    @ViewBuilder
    private var drillInPane: some View {
        switch section {
        case .provider:
            DashboardProviderPane(onEnableOnline: { openSettings() })
        case .overview, .burn, .value, .connections:
            EmptyView()
        }
    }

    /// Back affordance for every drill-in: an explicit button (Esc also works)
    /// plus a breadcrumb naming the tab the content will return to.
    private var backBar: some View {
        HStack(spacing: 12) {
            Button(action: { goBack() }) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .bold))
                    Text("Back")
                        .font(.sans(size: 13, weight: .medium))
                }
                .foregroundColor(PadzyTheme.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .overlay(
                    RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous)
                        .stroke(PadzyTheme.muted.opacity(0.35), lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Back (Esc or ⌘[)")
            .accessibilityLabel("Back to \(homeTab.accessibilityName)")
            .background {
                // ⌘[ is also Go › Back, but SwiftUI re-enables that item only when the menu
                // is validated (opened), so a drill-in reached by clicking would ignore ⌘[
                // until then (menu self-test, 2026-10-28). The window owns the key while a
                // drill-in is on screen; on a tab there is no back bar and the disabled menu
                // item correctly does nothing.
                Button("Back") { goBack() }
                    .keyboardShortcut("[", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

}

// MARK: - Previews

@MainActor
private func previewViewModel() -> DashboardViewModel {
    // Make every provider visible so the chip strip + panes render deterministically.
    for id in ProviderID.allCases { ProviderVisibility.setHidden(false, for: id) }
    let vm = DashboardViewModel()
    vm.lastSyncedAt = Date(timeIntervalSince1970: 1_769_000_000)
    vm.snapshots = [
        ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
            quotaWindows: [QuotaWindow(providerID: .claudeCode, type: .weekly, used: 94, limit: 100,
                                       resetAt: Date(timeIntervalSince1970: 1_769_400_000),
                                       confidence: .providerReported, source: "preview")],
            todayUsage: TokenUsage(inputTokens: 128_000, outputTokens: 42_000,
                                   cacheReadTokens: 512_000, cacheCreationTokens: 8_000,
                                   confidence: .exact),
            weekUsage: TokenUsage(inputTokens: 900_000, outputTokens: 300_000, confidence: .exact),
            warnings: []
        ),
        ProviderSnapshot(providerID: .cursor, displayName: "Grok Build", authStatus: .authenticated,
                         quotaWindows: [], todayUsage: .unavailable, weekUsage: .unavailable,
                         warnings: [ProviderWarning(message: "Plan: Pro", level: .info)]),
    ]
    vm.selectedProvider = .claudeCode
    return vm
}

#Preview("Window · small 640×480") {
    DashboardView().environmentObject(previewViewModel())
        .environment(BurnBoard(snapshot: .sample(now: Date())))
        .frame(width: 640, height: 480)
}

#Preview("Window · mid 900×640") {
    DashboardView().environmentObject(previewViewModel())
        .environment(BurnBoard(snapshot: .sample(now: Date())))
        .frame(width: 900, height: 640)
}

#Preview("Window · full 1440×900") {
    DashboardView().environmentObject(previewViewModel())
        .environment(BurnBoard(snapshot: .sample(now: Date())))
        .frame(width: 1440, height: 900)
}

#Preview("Plan-only · Antigravity") {
    UserDefaults.standard.set(true, forKey: "antigravityOnlineQuotaEnabled")
    let vm = previewViewModel()
    let reset5h = Date().addingTimeInterval(3 * 3600 + 20 * 60)
    let resetWeek = Date().addingTimeInterval(4 * 86_400 + 6 * 3600)
    vm.snapshots.append(ProviderSnapshot(
        providerID: .antigravity, displayName: "Antigravity", authStatus: .authenticated,
        quotaWindows: [
            QuotaWindow(providerID: .antigravity, type: .weekly, used: 46, limit: 100,
                        resetAt: resetWeek, confidence: .providerReported, source: "preview",
                        label: "Gemini Models", bucketKey: "ag_gemini_weekly"),
            QuotaWindow(providerID: .antigravity, type: .fiveHour, used: 12, limit: 100,
                        resetAt: reset5h, confidence: .providerReported, source: "preview",
                        label: "Gemini Models", bucketKey: "ag_gemini_5h"),
            QuotaWindow(providerID: .antigravity, type: .weekly, used: 91, limit: 100,
                        resetAt: resetWeek, confidence: .providerReported, source: "preview",
                        label: "Claude and GPT Models", bucketKey: "ag_claude_weekly"),
            QuotaWindow(providerID: .antigravity, type: .fiveHour, used: 68, limit: 100,
                        resetAt: reset5h, confidence: .providerReported, source: "preview",
                        label: "Claude and GPT Models", bucketKey: "ag_claude_5h"),
        ],
        todayUsage: .unavailable, weekUsage: .unavailable,
        warnings: [ProviderWarning(message: "Plan: Pro", level: .info)]
    ))
    vm.selectedProvider = .antigravity
    return DashboardView().environmentObject(vm)
        .environment(BurnBoard(snapshot: .sample(now: Date())))
        .frame(width: 1000, height: 800)
}

#Preview("Plan-only · Antigravity quota off/empty") {
    UserDefaults.standard.set(false, forKey: "antigravityOnlineQuotaEnabled")
    let vm = previewViewModel()
    vm.snapshots.append(ProviderSnapshot(
        providerID: .antigravity, displayName: "Antigravity", authStatus: .authenticated,
        quotaWindows: [],
        todayUsage: .unavailable, weekUsage: .unavailable,
        warnings: [ProviderWarning(message: "Plan: Pro", level: .info)]
    ))
    vm.selectedProvider = .antigravity
    return DashboardView().environmentObject(vm)
        .environment(BurnBoard(snapshot: .sample(now: Date())))
        .frame(width: 900, height: 640)
}
