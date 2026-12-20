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

    // Bundle version can't change at runtime — compute once.
    private static let appVersion = AppVersion.display(in: Bundle.main.infoDictionary)

    var body: some View {
        DrawerScaffold(title: "Settings", onClose: onClose,
            scrollTarget: viewModel.settingsCostFocus.map { "plan-cost-\($0.rawValue)" }
                ?? viewModel.settingsFocus.map(LiveQuotaSettingsSection.rowID)
        ) {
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
            MorningBriefingSection()
            BurnNudgesSection()
            appearanceSection
            LaunchAtLoginSection()
            versionSection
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

/// One agent's monthly plan price. Mono numerals in a `$`-prefixed, `/mo`-suffixed
/// field on `PadzyTheme.statusBar`; committed on blur/submit (never per keystroke).
/// Empty input clears the key — blank is "unset", distinct from "$0", and only
/// `nil` says the former, so the Value pane can tell them apart. Unparseable input
/// reverts to the stored value rather than writing garbage.
///
/// A preset menu (when the provider has a known catalog) prefills the field on
/// selection — an explicit pick commits immediately, same as typing. A `detected`
/// plan (best-effort, from `PlanDetector`) only ever prefills an *unset* field: the
/// row shows it badged and un-persisted until the user actually interacts with the
/// field (focuses it) — closing the drawer without touching it writes nothing, so
/// detection can never silently overwrite or fabricate a value (#51).
private struct PlanCostDrawerRow: View {
    let providerID: ProviderID
    let displayName: String
    let store: MaxxerPlanCostStore
    let detected: DetectedPlan?
    var focusOnOpen = false

    @State private var text: String = ""
    @State private var hasInteracted = false
    @FocusState private var isFocused: Bool

    private var presets: [PlanPreset] { PlanPresetCatalog.presets(for: providerID.rawValue) }

    /// `nil` once a value is saved — detection never overwrites it.
    private var suggestion: DetectedPlan? {
        PlanDetector.suggestedPlan(existingValue: store.monthlyUSD(for: providerID.rawValue), detected: detected)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                ProviderIcon(provider: providerID, size: 16)
                    .accessibilityHidden(true)

                Text(displayName)
                    .font(.sans(size: 13))
                    .foregroundColor(PadzyTheme.ink2)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if !presets.isEmpty {
                    presetMenu
                }
                // The field keeps its natural width ("$ 400.00 /mo"); the agent name gives way.
                priceField
                    .fixedSize()
            }

            if let suggestion {
                detectedCaption(suggestion)
            }
        }
        .onAppear {
            text = Self.fieldText(store.monthlyUSD(for: providerID.rawValue) ?? suggestion?.monthlyUSD)
        }
        .task(id: focusOnOpen) {
            guard focusOnOpen else { return }
            // The drawer mounts and scrolls to this row in the same update. Focus
            // after that presentation has settled; onAppear runs before attachment.
            do { try await Task.sleep(for: .milliseconds(200)) }
            catch { return }
            isFocused = true
        }
        .onChange(of: isFocused) { _, focused in
            if focused {
                hasInteracted = true
            } else {
                commit()
            }
        }
        // The drawer can be torn down without a focus change firing.
        .onDisappear { commit() }
    }

    private var priceField: some View {
        HStack(spacing: 3) {
            Text("$")
                .font(.mono(size: 11))
                .foregroundColor(text.isEmpty ? PadzyTheme.ink5 : PadzyTheme.ink2)
            TextField("unset", text: $text)
                .textFieldStyle(.plain)
                .font(.mono(size: 11))
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .foregroundColor(PadzyTheme.ink)
                .frame(width: 50)
                .focused($isFocused)
                .onSubmit { commit() }
                .accessibilityLabel("\(displayName) monthly plan cost in US dollars")
            Text("/mo")
                .font(.mono(size: 10))
                .foregroundColor(PadzyTheme.ink5)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous)
                .fill(PadzyTheme.statusBar)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous)
                .stroke(isFocused ? PadzyTheme.accent : PadzyTheme.border2, lineWidth: 1)
        )
    }

    /// Known-plan picker — a plain chip menu, not a text hint, so it stays legible
    /// in the drawer's tight width. Selecting an entry is an explicit user action
    /// (like typing a price) and commits immediately.
    private var presetMenu: some View {
        Menu {
            ForEach(presets) { preset in
                Button("\(preset.label) · $\(Self.fieldText(preset.monthlyUSD))/mo") {
                    applyPreset(preset.monthlyUSD)
                }
            }
        } label: {
            // A pull-down beside the field, symbol only, so the agent's name keeps the room.
            Label("\(displayName) plan presets", systemImage: "list.bullet")
                .labelStyle(.iconOnly)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(PadzyTheme.ink3)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Plan presets")
        .accessibilityLabel("\(displayName) plan presets")
    }

    /// Subtle disclosure for an un-persisted detected suggestion — never a second accent
    /// hue, one plain sentence naming its source.
    private func detectedCaption(_ plan: DetectedPlan) -> some View {
        HStack(spacing: 6) {
            Text("Detected from \(plan.source). Edit it, or leave it to confirm.")
                .font(.sans(size: 12))
                .foregroundColor(PadzyTheme.ink4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 34)
        .accessibilityElement(children: .combine)
    }

    private func applyPreset(_ amount: Double) {
        hasInteracted = true
        text = Self.fieldText(amount)
        store.setMonthlyUSD(amount, for: providerID.rawValue)
    }

    private func commit() {
        // An un-persisted detected suggestion the user never touched: leave it
        // alone rather than writing it on a stray blur/teardown.
        guard hasInteracted || suggestion == nil else { return }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else {
            store.setMonthlyUSD(nil, for: providerID.rawValue)
            text = ""
            return
        }

        let cleaned = trimmed
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")

        guard let value = Double(cleaned), value.isFinite, value >= 0 else {
            text = Self.fieldText(store.monthlyUSD(for: providerID.rawValue))
            return
        }

        store.setMonthlyUSD(value, for: providerID.rawValue)
        text = Self.fieldText(value)
    }

    /// Plain two-decimal text — no grouping separators, so it survives being read
    /// straight back by `commit()`.
    private static func fieldText(_ value: Double?) -> String {
        guard let value else { return "" }
        return String(format: "%.2f", value)
    }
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
