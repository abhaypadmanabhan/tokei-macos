import SwiftUI
import Sparkle
import AIUsageDashboardCore

/// Shared chrome for the right-hand drawers (Settings, Add agent): a full-window
/// scrim (tap to dismiss) and a trailing panel with a titled header + a scrolling
/// body. Width is `min(380, 92%)` of the window; the panel carries a 1px left
/// border and elevates on `PadzyTheme.panel`.
///
/// The slide (panel) + fade (scrim) transition is declared here; the caller mounts
/// / unmounts the drawer inside a reduce-motion-gated animation, so this stays a
/// pure presentation container.
struct DrawerScaffold<Content: View>: View {
    let title: String
    let onClose: () -> Void
    /// A row id to scroll to once the drawer opens (`.id(_:)` on that row); `nil` stays on top.
    var scrollTarget: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                // Scrim over the whole window — tap anywhere off the panel to dismiss.
                Rectangle()
                    .fill(PadzyTheme.scrim)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { onClose() }
                    .transition(.opacity)
                    .accessibilityLabel("Dismiss")
                    .accessibilityAddTraits(.isButton)

                // Panel.
                VStack(spacing: 0) {
                    header
                    HairlineDivider()
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: PadzySpace.xxl) {
                                content()
                            }
                            .padding(.horizontal, PadzySpace.xl)
                            .padding(.vertical, 22)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .task(id: scrollTarget) {
                            guard let scrollTarget else { return }
                            proxy.scrollTo(scrollTarget, anchor: .top)
                        }
                    }
                }
                .frame(width: min(380, geo.size.width * 0.92))
                .frame(maxHeight: .infinity)
                .background(PadzyTheme.panel)
                .overlay(alignment: .leading) {
                    Rectangle().fill(PadzyTheme.border2).frame(width: 1)
                }
                .transition(.move(edge: .trailing))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.sans(size: 15, weight: .semibold))
                .foregroundColor(PadzyTheme.ink)
            Spacer(minLength: 8)
            Button(action: onClose) {
                Text("\u{00D7}")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundColor(PadzyTheme.ink4)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
    }
}

/// The Settings right-hand drawer (WP-5 IA consolidation). Every control here is
/// backed by a real store — plan cost, the notification flag, the menu-bar readout
/// mode, and the Sparkle updater. The prior drill-in `SettingsPane`'s "soon"
/// placeholders (config presets, theme swatches, accent swatches, monthly limits,
/// channel pickers) are dropped rather than shipped inert.
struct SettingsDrawer: View {
    /// Closes the drawer (× / scrim / Escape all route here).
    let onClose: () -> Void

    @EnvironmentObject private var viewModel: DashboardViewModel
    @State private var loginItem = LoginItemModel.live()

    /// What the system menu-bar item renders — shared key with `MenuBarLabel`.
    @AppStorage(MenuBarDisplayMode.storageKey)
    private var menuBarModeRaw = MenuBarDisplayMode.todayTokens.rawValue

    private var menuBarMode: MenuBarDisplayMode {
        MenuBarDisplayMode(rawValue: menuBarModeRaw) ?? .todayTokens
    }

    /// Per-provider monthly plan price — the input the Value pane weighs against
    /// public API rates.
    private let planCosts = MaxxerPlanCostStore()

    /// Agents on the canvas (not signed out of the dashboard). Plan cost only makes
    /// sense for an agent you actually use; a removed/hidden agent is skipped.
    private var activeProviders: [ProviderID] {
        ProviderID.allCases.filter { AddAgentModel.isAdded($0) }
    }

    private static let appVersion = AppVersion.display(in: Bundle.main.infoDictionary)

    var body: some View {
        DrawerScaffold(title: "Settings", onClose: onClose,
            scrollTarget: viewModel.settingsCostFocus.map { "plan-cost-\($0.rawValue)" }
                ?? viewModel.settingsFocus.map(LiveQuotaSettingsSection.rowID)
        ) {
            AccountSetupSection()
            AgentConnectSection()
            planCostSection
            LiveQuotaSettingsSection(
                providers: quotaProviders,
                displayName: displayName,
                signInProblem: signInProblem,
                focused: viewModel.settingsFocus,
                accountID: viewModel.settingsAccountID,
                snapshot: { viewModel.snapshot(for: $0) },
                onRetry: { Task { await viewModel.refresh() } },
                claudeSyncedAt: viewModel.snapshot(for: .claudeCode)?.lastSyncedAt,
                onChange: { Task { await viewModel.refresh(afterSettingsChange: true) } }
            )
            QuotaAlertsSection(
                providers: quotaProviders.filter { !ProviderMetadata.billingOnlyProviders.contains($0) },
                displayName: displayName
            )
            MorningBriefingSection(loginItem: loginItem)
            BurnNudgesSection()
            appearanceSection
            LaunchAtLoginSection(loginItem: loginItem)
            versionSection
        }
        .onAppear { loginItem.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
        }
    }

    /// Agents on the canvas with a plan usage source.
    private var quotaProviders: [ProviderID] {
        activeProviders.filter { ProviderMetadata.liveQuotaProviders.contains($0) }
    }

    /// The latest warning an official sign-in produced on the last sync (401, 403, no usage).
    private func signInProblem(_ signIn: OfficialSignIn) -> String? {
        viewModel.snapshot(for: signIn.providerID)?.warnings
            .last(where: { $0.message.hasPrefix(signIn.warningPrefix) })?.message
    }

    private func displayName(_ id: ProviderID) -> String {
        viewModel.snapshot(for: id)?.displayName
            ?? id.rawValue.replacingOccurrences(of: "_", with: " ").capitalized
    }

    // MARK: 1 · Monthly plan cost

    private var planCostSection: some View {
        VStack(alignment: .leading, spacing: PadzySpace.m) {
            SectionHeading("Monthly plan cost")
            Text("Leave blank if an agent has no fixed plan.")
                .font(.sans(size: 11))
                .foregroundColor(PadzyTheme.ink5)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: PadzySpace.s) {
                ForEach(activeProviders, id: \.self) { id in
                    PlanCostDrawerRow(
                        providerID: id,
                        displayName: displayName(id),
                        store: planCosts,
                        detected: detectedPlan(for: id),
                        focusOnOpen: viewModel.settingsCostFocus == id
                    )
                    .id("plan-cost-\(id.rawValue)")
                }
            }
        }
    }

    /// Detection dispatch seam: one provider wired (Cursor, from its already-parsed
    /// plan label), the rest are `PlanDetector`'s research stubs (`nil` for now).
    private func detectedPlan(for id: ProviderID) -> DetectedPlan? {
        switch id {
        case .cursor:
            let planLabel = viewModel.snapshot(for: .cursor).flatMap { ProviderMetadata.planText(from: $0.warnings) }
            return PlanDetector.detectCursorPlan(planLabel: planLabel)
        default:
            return nil
        }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: PadzySpace.m) {
            SectionHeading("Appearance")

            VStack(alignment: .leading, spacing: 8) {
                Text("Menu bar shows")
                    .font(.sans(size: 13))
                    .foregroundColor(PadzyTheme.ink2)
                menuBarSegments
                Text(menuBarMode.hint)
                    .font(.sans(size: 11))
                    .foregroundColor(PadzyTheme.ink5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The real menu-bar readout control — a segmented picker over `MenuBarDisplayMode`,
    /// persisting to the key `MenuBarLabel` reads.
    private var menuBarSegments: some View {
        HStack(spacing: 0) {
            ForEach(Array(MenuBarDisplayMode.allCases.enumerated()), id: \.element.id) { index, mode in
                let isSelected = menuBarMode == mode
                Button {
                    menuBarModeRaw = mode.rawValue
                } label: {
                    Text(mode.title)
                        .font(.sans(size: 13))
                        .foregroundColor(isSelected ? PadzyTheme.ink : PadzyTheme.ink4)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 4)
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(isSelected ? PadzyTheme.ink : Color.clear)
                                .frame(height: 2)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode.accessibilityTitle)
                .accessibilityValue(isSelected ? "selected" : "not selected")
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)

                if index < MenuBarDisplayMode.allCases.count - 1 {
                    Rectangle()
                        .fill(PadzyTheme.border2)
                        .frame(width: 1, height: 18)
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous)
                .stroke(PadzyTheme.border2, lineWidth: 1)
        )
    }

    // MARK: Version

    private var versionSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HairlineDivider()
            VStack(alignment: .leading, spacing: PadzySpace.m) {
                if let version = Self.appVersion {
                    HStack(spacing: 12) {
                        Text("Version")
                            .font(.sans(size: 13))
                            .foregroundColor(PadzyTheme.ink2)
                        Spacer(minLength: 8)
                        Text(version)
                            .font(.mono(size: 12))
                            .foregroundColor(PadzyTheme.ink3)
                    }
                }

                HStack(spacing: 12) {
                    Button(action: { AppDelegate.shared?.checkForUpdates() }) {
                        Text("Check for updates")
                            .font(.sans(size: 12, weight: .medium))
                            .foregroundColor(canCheckForUpdates ? PadzyTheme.ink : PadzyTheme.ink5)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canCheckForUpdates)
                    .accessibilityLabel("Check for updates")

                    Spacer(minLength: 8)

                    Text(updateStatusText)
                        .font(.sans(size: 12))
                        .foregroundColor(PadzyTheme.ink5)
                        .lineLimit(1)
                }

                if let updater = AppDelegate.shared?.updater.updater {
                    AutomaticUpdateSection(updater: updater)
                }
            }
            .padding(.top, PadzySpace.l)
        }
    }

    // MARK: Sparkle status (read-only, real updater state)

    private var canCheckForUpdates: Bool {
        AppDelegate.shared?.updater.updater.canCheckForUpdates ?? true
    }

    private var updateStatusText: String {
        guard let date = AppDelegate.shared?.updater.updater.lastUpdateCheckDate else {
            return "Not checked yet"
        }
        return "Checked \(Self.updateDateFormatter.string(from: date))"
    }

    private static let updateDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, HH:mm"
        return formatter
    }()
}

// MARK: - Previews

@MainActor
private func mockVM(_ ids: [ProviderID]) -> DashboardViewModel {
    let vm = DashboardViewModel()
    vm.snapshots = ids.map {
        ProviderSnapshot(providerID: $0,
                         displayName: $0.rawValue.replacingOccurrences(of: "_", with: " ").capitalized,
                         authStatus: .authenticated, quotaWindows: [],
                         todayUsage: .unavailable, weekUsage: .unavailable, warnings: [])
    }
    return vm
}

#Preview("Settings drawer") {
    ZStack {
        PadzyTheme.ground.ignoresSafeArea()
        SettingsDrawer(onClose: {})
            .environmentObject(mockVM(ProviderID.allCases))
    }
    .frame(width: 900, height: 700)
    .preferredColorScheme(.dark)
}
