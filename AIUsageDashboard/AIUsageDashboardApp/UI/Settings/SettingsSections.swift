import ServiceManagement
import SwiftUI
import AIUsageDashboardCore

// The Settings drawer's live-quota, alert and login-item sections. Their own file because
// each is a self-contained block with its own store; `SettingsDrawer.swift` arranges them.

/// One switch per provider that can read live quota over the network (from
/// `ProviderMetadata`). The switch
/// is the same key the provider reads at fetch time; a change re-syncs at once.
struct LiveQuotaSettingsSection: View {
    let providers: [ProviderID]
    let displayName: (ProviderID) -> String
    /// The provider's latest warning for an official sign-in, for the row under its switch.
    var signInProblem: (OfficialSignIn) -> String? = { _ in nil }
    /// The provider a status line's "Open setup" asked for: its rows carry a quiet outline.
    var focused: ProviderID?
    var accountID: String?
    /// The provider's latest snapshot, so the focused setup names the failing profile and
    /// says so once a Retry has signed it back in.
    var snapshot: (ProviderID) -> ProviderSnapshot? = { _ in nil }
    var onRetry: () -> Void = {}
    var claudeSyncedAt: Date?
    let onChange: () -> Void

    /// The scroll id of a provider's rows, for `DrawerScaffold.scrollTarget`.
    static func rowID(_ id: ProviderID) -> String { "setup-\(id.rawValue)" }

    var body: some View {
        VStack(alignment: .leading, spacing: PadzySpace.m) {
            SectionHeading("Live quota")
            Text("Network switches let Tokei request quota from those providers.")
                .font(.sans(size: 11))
                .foregroundColor(PadzyTheme.ink5)
                .fixedSize(horizontal: false, vertical: true)
            // Rows of one provider sit closer together than the providers do.
            VStack(spacing: PadzySpace.l) {
                ForEach(providers, id: \.self) { id in
                    VStack(alignment: .leading, spacing: PadzySpace.s) {
                        if id == .claudeCode {
                            ClaudeStatusLineRow(syncedAt: claudeSyncedAt, onChange: onChange)
                        }
                        if let key = ProviderMetadata.liveQuotaEnabledKey(for: id) {
                            LiveQuotaToggleRow(providerID: id, name: displayName(id), key: key, onChange: onChange)
                        }
                        if id == .grok {
                            Text("""
                                To keep this current, Tokei runs `grok models` to renew the Grok CLI's \
                                sign-in when it expires.
                                """)
                                .font(.sans(size: 11))
                                .foregroundColor(PadzyTheme.ink5)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let signIn = OfficialSignIn(providerID: id) {
                            OfficialSignInRow(signIn: signIn, lastProblem: signInProblem(signIn), onChange: onChange)
                        }
                        // Arrived from "Sign in again": the step that signs in the failing
                        // profile and Retry, until a Retry reads the provider again.
                        if focused == id,
                           let line = SignInSteps.focusedLine(
                            for: id, name: displayName(id), snapshot: snapshot(id), accountID: accountID
                           ) {
                            Text(line.text)
                                .font(.sans(size: 14))
                                .foregroundColor(PadzyTheme.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                            if line.needsRetry {
                                Button("Retry", action: onRetry)
                                    .controlSize(.regular)
                                    .accessibilityLabel("Retry \(displayName(id))")
                            }
                        }
                    }
                    // Same inset on every group; the one "Open setup" asked for is filled.
                    .padding(PadzySpace.s)
                    .background(
                        RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous)
                            .fill(focused == id ? PadzyTheme.hairline : Color.clear)
                    )
                    .id(Self.rowID(id))
                }
            }
        }
    }
}

private struct LiveQuotaToggleRow: View {
    let providerID: ProviderID
    let name: String
    let onChange: () -> Void
    @AppStorage private var enabled: Bool

    init(providerID: ProviderID, name: String, key: String, onChange: @escaping () -> Void) {
        self.providerID = providerID
        self.name = name
        self.onChange = onChange
        // The wrapped default only applies when nothing is registered for the key; the App
        // registers the on-by-default ones (Codex, Gemini) at launch.
        _enabled = AppStorage(wrappedValue: false, key)
    }

    var body: some View {
        Toggle(isOn: $enabled) {
            HStack(spacing: 10) {
                ProviderIcon(provider: providerID, size: 16)
                    .accessibilityHidden(true)
                Text(name)
                    .font(.sans(size: 13))
                    .foregroundColor(PadzyTheme.ink2)
            }
        }
        .toggleStyle(.padzy)
        .onChange(of: enabled) { onChange() }
        .help(ConnectionRow.liveDisclosure(for: providerID))
        .accessibilityLabel("Live quota for \(name)")
    }
}

/// Quota alerts: the existing master switch, the predictive "runs out before reset" warning
/// (`predictiveQuotaWarningsEnabled`) and per-provider thresholds
/// (`notificationThresholds.<providerID>`), all read by the notification engine.
struct QuotaAlertsSection: View {
    let providers: [ProviderID]
    let displayName: (ProviderID) -> String

    @AppStorage(NotificationEngine.notificationsEnabledKey) private var notificationsEnabled = true
    @AppStorage(AlertSettings.predictiveWarningsKey) private var predictiveEnabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: PadzySpace.m) {
            SectionHeading("Quota alerts")
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $notificationsEnabled) {
                    Text("Alert when a window crosses a threshold")
                        .font(.sans(size: 13))
                        .foregroundColor(PadzyTheme.ink2)
                }
                .toggleStyle(.padzy)
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $predictiveEnabled) {
                    Text("Warn before a window runs out")
                        .font(.sans(size: 13))
                        .foregroundColor(PadzyTheme.ink2)
                }
                .toggleStyle(.padzy)
                Text("Once per window, when it is on course to run out 15 minutes or more before its reset.")
                    .font(.sans(size: 11))
                    .foregroundColor(PadzyTheme.ink5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if notificationsEnabled && !providers.isEmpty {
                VStack(alignment: .leading, spacing: PadzySpace.s) {
                    Text("Thresholds, % used (up to four, blank for 80, 95)")
                        .font(.sans(size: 11))
                        .foregroundColor(PadzyTheme.ink5)
                    ForEach(providers, id: \.self) { id in
                        AlertThresholdRow(providerID: id, name: displayName(id))
                    }
                }
            }
        }
    }
}

/// Morning delivery has its own opt-out and local whole-hour preference.
struct MorningBriefingSection: View {
    @State private var authorization = NotificationAuthorizationModel.live()
    @AppStorage(MorningBriefing.enabledKey) private var briefingEnabled = true
    @AppStorage(MorningBriefing.hourKey) private var hour = MorningBriefing.defaultHour
    @AppStorage(NotificationEngine.notificationsEnabledKey) private var notificationsEnabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: PadzySpace.m) {
            SectionHeading("Morning briefing")
            if authorization.isDenied {
                Text("macOS is blocking Tokei's notifications, so the briefing can't reach you.")
                    .font(.sans(size: 11))
                    .foregroundColor(PadzyTheme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open System Settings") {
                    NSWorkspace.shared.open(NotificationAuthorizationModel.settingsURL)
                }
                .font(.sans(size: 12, weight: .medium))
            }
            Toggle("Morning briefing", isOn: $briefingEnabled)
                .font(.sans(size: 13))
                .foregroundColor(PadzyTheme.ink2)
                .toggleStyle(.padzy)
                .disabled(!notificationsEnabled)
            Picker("Hour", selection: $hour) {
                ForEach(0..<24, id: \.self) { value in
                    Text(String(format: "%02d:00", value)).tag(value)
                }
            }
            .pickerStyle(.menu)
            .font(.sans(size: 13))
            .foregroundColor(PadzyTheme.ink2)
            .disabled(!notificationsEnabled || !briefingEnabled)
            Text(notificationsEnabled
                ? "On the first refresh after this local hour, see which plan has capacity to use."
                : "Alerts are off above, so the briefing is off too.")
                .font(.sans(size: 11))
                .foregroundColor(PadzyTheme.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { await authorization.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await authorization.refresh() }
        }
    }
}

/// The burn nudge switch (2026-11-14 contract `BurnNudgePolicy`): on unless turned off. The burn
/// engine also needs the alerts master switch, so with that off this one is disabled and says why.
struct BurnNudgesSection: View {
    @AppStorage(BurnNudgePolicy.enabledKey) private var nudgesEnabled = true
    @AppStorage(NotificationEngine.notificationsEnabledKey) private var notificationsEnabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: PadzySpace.m) {
            SectionHeading("Burn nudges")
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $nudgesEnabled) {
                    Text("Nudge me before unused plan capacity resets")
                        .font(.sans(size: 13))
                        .foregroundColor(PadzyTheme.ink2)
                }
                .toggleStyle(.padzy)
                .disabled(!notificationsEnabled)
                Text(notificationsEnabled
                    ? "Up to \(BurnNudgePolicy.maxPerDay) a day, when a window resets soon with plenty left."
                    : "Alerts are off above, so nudges are off too.")
                    .font(.sans(size: 11))
                    // ink3, not the drawer's usual ink5: 4.5:1 for small text (WP-C AC 8).
                    .foregroundColor(PadzyTheme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One provider's thresholds as "80, 95": committed on Return or blur like the plan-cost
/// field; a value the engine cannot use reverts with a one-line hint instead of being saved.
private struct AlertThresholdRow: View {
    let providerID: ProviderID
    let name: String

    @State private var text = ""
    @State private var rejected = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            HStack(spacing: 12) {
                ProviderIcon(provider: providerID, size: 16)
                    .accessibilityHidden(true)
                Text(name)
                    .font(.sans(size: 13))
                    .foregroundColor(PadzyTheme.ink2)
                    .lineLimit(1)
                Spacer(minLength: 8)
                TextField(AlertSettings.text(AlertSettings.defaultThresholds), text: $text)
                    .textFieldStyle(.plain)
                    .font(.mono(size: 12))
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .foregroundColor(PadzyTheme.ink)
                    .frame(width: 104)
                    .focused($isFocused)
                    .onSubmit { commit() }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: PadzyRadius.chip, style: .continuous)
                            .fill(PadzyTheme.statusBar)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: PadzyRadius.chip, style: .continuous)
                            .stroke(isFocused ? PadzyTheme.accent : PadzyTheme.border2, lineWidth: 1)
                    )
                    .accessibilityLabel("\(name) alert thresholds, percent used")
                Text("%")
                    .font(.mono(size: 12))
                    .foregroundColor(PadzyTheme.ink5)
            }
            if rejected {
                Text("Use whole numbers from 1 to 100, up to four.")
                    .font(.sans(size: 11))
                    .foregroundColor(PadzyTheme.ink3)
            }
        }
        .onAppear { text = storedText }
        .onChange(of: isFocused) { _, focused in if !focused { commit() } }
        .onDisappear { commit() }
    }

    /// Blank when the provider uses the default, so the placeholder shows it.
    private var storedText: String {
        let key = AlertSettings.thresholdsKey(for: providerID)
        guard UserDefaults.standard.object(forKey: key) != nil else { return "" }
        return AlertSettings.text(AlertSettings.thresholds(for: providerID))
    }

    private func commit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            AlertSettings.setThresholds(nil, for: providerID)
            rejected = false
            return
        }
        guard let values = AlertSettings.parse(trimmed) else {
            rejected = true
            text = storedText
            return
        }
        rejected = false
        text = AlertSettings.text(AlertSettings.setThresholds(values, for: providerID))
    }
}

/// Launch at login through `SMAppService.mainApp`. Its status is read back after every
/// change, so the row shows what macOS decided, including "needs approval".
struct LaunchAtLoginSection: View {
    @State private var status = SMAppService.mainApp.status
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: PadzySpace.s) {
            SectionHeading("Startup")
            Toggle(isOn: Binding(get: { status == .enabled || status == .requiresApproval }, set: set)) {
                Text("Open Tokei at login")
                    .font(.sans(size: 13))
                    .foregroundColor(PadzyTheme.ink2)
            }
            .toggleStyle(.padzy)
            if status == .requiresApproval {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Needs approval in System Settings › General › Login Items.")
                        .font(.sans(size: 11))
                        .foregroundColor(PadzyTheme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open") { SMAppService.openSystemSettingsLoginItems() }
                        .buttonStyle(.plain)
                        .font(.sans(size: 11, weight: .semibold))
                        .foregroundColor(PadzyTheme.ink)
                }
            }
            if let failure {
                Text(failure)
                    .font(.sans(size: 11))
                    .foregroundColor(PadzyTheme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { status = SMAppService.mainApp.status }
    }

    private func set(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            failure = nil
        } catch {
            failure = "macOS did not change it: \(error.localizedDescription). Nothing else was changed."
        }
        status = SMAppService.mainApp.status
    }
}
