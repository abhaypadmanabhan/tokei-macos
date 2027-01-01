import SwiftUI
import AIUsageDashboardCore

/// One agent's management card on the Agents tab (WP-5 rebuild to the "Tokei
/// Dashboard" mockup, outline L235-266). Everything on the card is bound to real
/// state — no mock toggles:
///
/// - **Show** writes `ProviderVisibility` (include/exclude from every total). The
///   card dims when hidden, matching the mockup's opacity cue.
/// - **Watching / Rescan** reflects that Tokei watches every detected agent's
///   local logs; Rescan re-reads them (`viewModel.refresh()`). There is no
///   per-agent "pause", so the dot is an honest status indicator, not a fake
///   toggle.
/// - **Live quota** only appears for the providers that actually expose an
///   online connector (`ProviderMetadata.liveQuotaProviders`); its switch is
///   the same `@AppStorage` flag the connector reads at fetch time, and the off /
///   connecting / live state is derived from whether a live window has landed.
///   Local-only agents read "Local logs only" instead of a dead toggle.
///
/// The one place anything leaves the Mac — Cursor's authenticated request — keeps
/// its explicit disclosure line; the general privacy note lives in the footer.
struct ConnectionRow: View {
    let providerID: ProviderID

    @EnvironmentObject private var viewModel: DashboardViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Include-in-totals flag, mirrored straight from `ProviderVisibility`'s key so
    /// flipping Show here updates every surface that filters by visibility.
    @AppStorage private var hiddenFlag: Bool
    /// The connector's live-quota opt-in (same key the fetch path reads). A sentinel
    /// key keeps `@AppStorage` valid for local-only providers; it always reads false.
    @AppStorage private var liveEnabled: Bool
    /// Transient: a Rescan is in flight (re-reading local logs).
    @State private var rescanning = false

    init(providerID: ProviderID) {
        self.providerID = providerID
        _hiddenFlag = AppStorage(wrappedValue: false, ProviderVisibility.key(for: providerID))
        _liveEnabled = AppStorage(
            wrappedValue: false,
            ProviderMetadata.liveQuotaEnabledKey(for: providerID) ?? "connections.noLive.\(providerID.rawValue)"
        )
    }

    // MARK: Derived state

    private var snapshot: ProviderSnapshot? { viewModel.snapshot(for: providerID) }

    private var displayName: String {
        snapshot?.displayName
            ?? providerID.rawValue.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private var path: String {
        ProviderMetadata.localPaths(for: providerID).first ?? "—"
    }

    private var capability: ProviderCapabilityTier {
        ProviderCapabilityTier.classify(snapshot)
    }

    private var connectable: Bool {
        ProviderMetadata.liveQuotaProviders.contains(providerID)
    }

    private var hasLiveData: Bool {
        viewModel.gaugeUtilizations.contains { $0.providerID == providerID }
            || viewModel.sharedPoolReading(for: providerID) != nil
            // Copilot's billing meters are counts, never a gauge; a provider-reported one is live.
            || (providerID == .copilot && snapshot?.quotaWindows.contains {
                $0.type == .credits && $0.confidence == .providerReported && $0.observedAt != nil
            } == true)
    }

    private var show: Bool { !hiddenFlag }

    private var showBinding: Binding<Bool> {
        Binding(get: { !hiddenFlag }, set: { hiddenFlag = !$0 })
    }

    /// Off → connecting (enabled, first window not yet in) → live. Local-only providers
    /// never reach this — they show "Local logs only".
    private enum LiveState { case off, connecting, live }
    private var liveState: LiveState {
        guard liveEnabled else { return .off }
        return hasLiveData ? .live : .connecting
    }

    // MARK: Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            identityRow
            HairlineDivider()
            controlRow
            HStack(spacing: 12) {
                Toggle("Suggest in routing", isOn: Binding(
                    get: { !viewModel.routingPermanentExcludedProviders.contains(providerID) },
                    set: { viewModel.setSuggestInRouting($0, for: providerID) }
                ))
                .toggleStyle(.switch)
                .accessibilityLabel("Suggest \(displayName) in routing")
                if viewModel.routingSkippedProviders.contains(providerID) {
                    Text("Skipped until tomorrow")
                    Button("Undo") { viewModel.undoRoutingSkip(for: providerID) }
                        .accessibilityLabel("Undo skip for \(displayName)")
                } else {
                    Button("Skip today") { viewModel.skipRoutingToday(for: providerID) }
                        .disabled(viewModel.routingPermanentExcludedProviders.contains(providerID))
                        .accessibilityLabel("Skip \(displayName) today")
                }
            }
            .controlSize(.small)
            .font(.sans(size: 12))
            .foregroundColor(PadzyTheme.ink3)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .background(PadzyTheme.window)
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(PadzyTheme.hairline, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .opacity(show ? 1 : 0.55)
        .animation(reduceMotion ? nil : PadzyMotion.quick, value: show)
    }

    // MARK: Identity row

    private var identityRow: some View {
        HStack(alignment: .center, spacing: 12) {
            ProviderIcon(provider: providerID, size: 20)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 9) {
                    Text(displayName)
                        .font(.sans(size: 13.5, weight: .semibold))
                        .foregroundColor(PadzyTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    capabilityChip
                }
                Text(path)
                    .font(.mono(size: 10.5))
                    .foregroundColor(PadzyTheme.ink5)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Text("Show")
                    .font(.sans(size: 11))
                    .foregroundColor(PadzyTheme.ink5)
                Toggle("", isOn: showBinding)
                    .labelsHidden()
                    .toggleStyle(.padzy)
                    .accessibilityLabel("Show \(displayName) in totals")
            }
            .fixedSize()
        }
        .padding(16)
    }

    private var capabilityChip: some View {
        let label = capability.label(for: snapshot, liveEnabled: connectable ? liveEnabled : nil)
        return Text(label)
            .font(.sans(size: 12))
            .foregroundColor(PadzyTheme.ink3)
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel("Capability: \(label)")
    }

    // MARK: Control row

    private var controlRow: some View {
        HStack(spacing: 12) {
            watchIndicator
            rescanButton
            Spacer(minLength: 8)
            liveQuotaControl
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// Honest status, not a toggle: Tokei watches every detected agent's local logs.
    private var watchIndicator: some View {
        HStack(spacing: 6) {
            Text(snapshot == nil ? "Not found" : "Watching")
                .font(.sans(size: 11))
                .foregroundColor(PadzyTheme.ink3)
        }
        .accessibilityElement(children: .combine)
    }

    private var rescanButton: some View {
        Button {
            guard !rescanning else { return }
            rescanning = true
            Task {
                await viewModel.refresh()
                rescanning = false
            }
        } label: {
            Text(rescanning ? "Rescanning…" : "Rescan")
                .font(.sans(size: 10.5))
                .foregroundColor(PadzyTheme.ink3)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .overlay(
                    RoundedRectangle(cornerRadius: PadzyRadius.chip, style: .continuous)
                        .stroke(PadzyTheme.border2, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(rescanning)
        .accessibilityLabel("Rescan \(displayName)'s local logs")
    }

    @ViewBuilder
    private var liveQuotaControl: some View {
        if providerID == .claudeCode {
            Button("Plan usage settings") { viewModel.showingSettings = true }
                .help("Get plan usage from the Claude Code status line.")
        } else if connectable {
            HStack(spacing: 8) {
                Text("Live quota \(liveStateLabel)")
                    .font(.sans(size: 12))
                    .foregroundColor(liveDotColor)
                Toggle("", isOn: $liveEnabled)
                    .labelsHidden()
                    .toggleStyle(.padzy)
                    .onChange(of: liveEnabled) {
                        Task { await viewModel.refresh(afterSettingsChange: true) }
                    }
                    .accessibilityLabel("Live quota for \(displayName)")
            }
            .fixedSize()
            .help(Self.liveDisclosure(for: providerID))
        } else {
            Text("Local logs only")
                .font(.sans(size: 12))
                .foregroundColor(PadzyTheme.ink4)
        }
    }

    private var liveStateLabel: String {
        switch liveState {
        case .off: return "off"
        case .connecting: return "connecting"
        case .live: return "on"
        }
    }

    private var liveDotColor: Color {
        switch liveState {
        case .off: return PadzyTheme.ink5
        case .connecting: return PadzyTheme.warn
        case .live: return PadzyTheme.good
        }
    }

    // MARK: Disclosure (now shown on hover over the live-quota control)

    /// Per-provider live-quota disclosure — the exact honesty the prior Connections
    /// list carried. Cursor is the one case that makes an outbound request; that is
    /// said plainly.
    static func liveDisclosure(for providerID: ProviderID) -> String {
        switch providerID {
        case .cursor:
            return "Makes an authenticated request to Grok Build's servers using your local session token "
                + "to fetch real token and quota usage."
        case .antigravity:
            return "Reads live quota from the running Antigravity app on your Mac. No token is stored or sent anywhere."
        case .gemini:
            return "Asks Google for your Gemini quota with the Gemini CLI's sign-in on this Mac."
                + " Run `gemini` once to sign in."
        case .copilot:
            return "Asks GitHub's official billing API for your own Copilot usage this month, with the token"
                + " you paste in Settings. Org- or enterprise-paid seats are not included."
        case .opencode:
            return "Asks OpenCode's official Go usage endpoint for your Go limits,"
                + " with the API key you paste in Settings."
        default:
            return ""
        }
    }
}

// MARK: - Previews

@MainActor
private func mockViewModel(_ snapshots: [ProviderSnapshot]) -> DashboardViewModel {
    let vm = DashboardViewModel()
    vm.snapshots = snapshots
    return vm
}

@MainActor
private func mockSnapshot(
    _ id: ProviderID,
    name: String,
    windows: [QuotaWindow] = [],
    today: TokenUsage = .unavailable
) -> ProviderSnapshot {
    ProviderSnapshot(
        providerID: id,
        displayName: name,
        authStatus: .authenticated,
        quotaWindows: windows,
        todayUsage: today,
        weekUsage: .unavailable,
        warnings: []
    )
}

#Preview("Agent cards") {
    VStack(spacing: 10) {
        ConnectionRow(providerID: .claudeCode)
        ConnectionRow(providerID: .codex)
        ConnectionRow(providerID: .cursor)
    }
    .padding(28)
    .frame(width: 640)
    .environmentObject(mockViewModel([
        mockSnapshot(.claudeCode, name: "Claude Code",
                     today: TokenUsage(inputTokens: 82_000_000, confidence: .exact)),
        mockSnapshot(.codex, name: "Codex",
                     today: TokenUsage(inputTokens: 8_000_000, confidence: .localParsed)),
        mockSnapshot(.cursor, name: "Grok Build")
    ]))
    .background(PadzyTheme.ground)
}
