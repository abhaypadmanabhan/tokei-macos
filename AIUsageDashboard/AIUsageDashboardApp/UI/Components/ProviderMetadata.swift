import Foundation
import AIUsageDashboardCore

/// Honest capability tier for a provider row, derived from installation state and
/// the public `ProviderSnapshot` shape (no access to the provider-side `ProviderCapabilities`
/// OptionSet, which never crosses into UI). A provider can move between tiers as
/// its snapshot changes (e.g. Cursor moves from `.planOnly` to `.fullMetrics` the
/// moment the network-usage toggle starts returning real token data) — the UI
/// never hardcodes a tier per provider ID.
enum ProviderCapabilityTier {
    case fullMetrics
    case planOnly
    case detectionOnly
    case notInstalled

    var label: String {
        switch self {
        case .fullMetrics: return "Full metrics"
        case .planOnly: return "Plan only until online is on"
        case .detectionOnly: return "Detection only"
        case .notInstalled: return "Not installed"
        }
    }

    static func classify(_ snapshot: ProviderSnapshot?, installed: Bool) -> ProviderCapabilityTier {
        guard installed, let snapshot else { return .notInstalled }

        let hasTokenData = snapshot.todayUsage.confidence != .unavailable
            || snapshot.weekUsage.confidence != .unavailable
            || (snapshot.monthUsage?.confidence).map { $0 != .unavailable } ?? false
            || (snapshot.lifetimeUsage?.confidence).map { $0 != .unavailable } ?? false
        if hasTokenData { return .fullMetrics }

        let hasPlanSignal = ProviderMetadata.planText(from: snapshot.warnings) != nil
        let hasQuotaSignal = snapshot.quotaWindows.contains { $0.confidence != .unavailable }
        let hasCostSignal = snapshot.costUsage?.amount != nil
        if hasPlanSignal || hasQuotaSignal || hasCostSignal { return .planOnly }

        return .detectionOnly
    }
}

/// Connected agents must be detected locally or added by the person. Snapshot
/// presence alone is not detection: even an absent provider returns a snapshot.
enum ConnectionsList {
    static func agents(
        snapshots: [ProviderSnapshot],
        isInstalled: (ProviderID) -> Bool,
        isAdded: (ProviderID) -> Bool
    ) -> [ProviderID] {
        let providers = Set(snapshots.map(\.providerID))
        return ProviderID.allCases.filter { providers.contains($0) && (isInstalled($0) || isAdded($0)) }
    }
}

/// Static, UI-only facts about each provider that never need Core access: local
/// paths, live-quota settings, and plan/tier display text.
enum ProviderMetadata {
    static let liveQuotaProviders: Set<ProviderID> = [
        .claudeCode, .codex, .cursor, .antigravity, .grok, .copilot, .opencode
    ]

    /// Live sources that report counts and dollars, never a percent of a limit (Copilot's
    /// GitHub billing). They get a live switch but no pending gauge and no alert thresholds.
    static let billingOnlyProviders: Set<ProviderID> = [.copilot]

    static let networkDefaultsOn: [String: Bool] = [:]

    static func showsPendingQuota(for providerID: ProviderID) -> Bool {
        // Codex still reads local logs when its optional CLI probe has no window.
        providerID != .codex && !billingOnlyProviders.contains(providerID) && liveQuotaProviders.contains(providerID)
    }

    static func liveQuotaEnabledKey(for providerID: ProviderID) -> String? {
        switch providerID {
        case .codex: return CodexProvider.liveQuotaEnabledKey
        case .cursor: return "cursorNetworkUsageEnabled"
        case .antigravity: return "antigravityOnlineQuotaEnabled"
        case .gemini: return nil
        case .grok: return GrokProvider.networkUsageEnabledKey
        case .copilot: return OfficialSignIn.githubBilling.liveEnabledKey
        case .opencode: return OfficialSignIn.opencodeGo.liveEnabledKey
        default: return nil
        }
    }

    /// Each live switch's value before the person touches it, as the app registers it at
    /// launch. A connector whose key is not listed reads an unset switch as off.
    static let liveUsageDefaults = CodexProvider.liveQuotaDefaults.merging(networkDefaultsOn) { $1 }

    /// Whether a provider's live (online) usage is switched on, read from the same key and
    /// default its connector reads. `nil` when Settings has no live switch for it: Claude
    /// reports through its status line, and Gemini's `geminiNetworkUsageEnabled` (default
    /// on) only gates an injected quota client, which the shipped registry never supplies.
    static func liveUsageEnabled(for providerID: ProviderID, in defaults: UserDefaults = .standard) -> Bool? {
        guard let key = liveQuotaEnabledKey(for: providerID) else { return nil }
        guard defaults.object(forKey: key) != nil else { return liveUsageDefaults[key] ?? false }
        return defaults.bool(forKey: key)
    }

    /// Exact local path(s) this provider reads from, for the "we only read this"
    /// disclosure. Sourced from each provider's real default file location
    /// (verified against Core/Providers/*.swift and the Patch Bible's machine-
    /// verified paths for Cursor/Antigravity) — never a guess.
    static func localPaths(for providerID: ProviderID) -> [String] {
        switch providerID {
        case .claudeCode:
            return ["~/.claude/projects"]
        case .codex:
            return ["~/.codex/sessions"]
        case .cline:
            return ["~/.cline/data/sessions"]
        case .cursor:
            return ["~/Library/Application Support/Cursor/User/globalStorage/state.vscdb"]
        case .antigravity:
            return ["~/Library/Application Support/Antigravity/User/globalStorage/state.vscdb", "~/.gemini/antigravity"]
        case .opencode:
            return ["~/.local/share/opencode"]
        case .gemini:
            return []
        case .copilot:
            return [
                "~/.copilot",
                "~/.vscode/extensions",
                "~/Library/Application Support/Code/User/globalStorage/github.copilot-chat"
            ]
        case .grok:
            return ["~/.grok/auth.json"]
        }
    }

    /// Extracts plan/tier text from a `"Plan: <text>"` info warning. This is a
    /// convention, not a type — the Cursor/Antigravity connectors (Round 2 WP-1/2)
    /// are documented in the Bible to surface plan/tier exactly this way since
    /// `ProviderSnapshot` gets no new stored field this round. Integration-verify
    /// the literal wording once those packages merge.
    static func planText(from warnings: [ProviderWarning]) -> String? {
        for warning in warnings where warning.level == .info {
            if let range = warning.message.range(of: "Plan:", options: [.caseInsensitive]) {
                let text = warning.message[range.upperBound...].trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { return text }
            }
        }
        return nil
    }
}

/// What a provider's Overview › Quota row says when it has no live reading. Each case is
/// a state a person can act on or ignore; none is a spinner that never ends.
enum QuotaGap: Equatable {
    /// Its live-quota toggle is off: say so, with one action into Settings.
    case networkOff
    /// Toggle on and a sync is running right now.
    case checking
    /// Toggle on, the last sync finished, nothing usable came back; the reason when known.
    case noReading(reason: String?)
    /// No live connector at all: named once on the "no live quota" line, never a bar.
    case noSource

    /// Why a provider with no live reading has none.
    static func classify(
        _ providerID: ProviderID,
        isEnabled: (String) -> Bool,
        isSyncing: Bool,
        reason: String?,
        reportsNoSource: Bool = false,
        claudeStatus: ClaudeStatusLine.Status? = nil
    ) -> QuotaGap {
        if providerID == .claudeCode {
            switch claudeStatus ?? .off {
            case .off: return .networkOff
            case .waiting, .received: return .noReading(reason: "send a message in Claude Code to update plan usage")
            case .reconnect, .unavailable: return .networkOff
            }
        }
        guard let key = ProviderMetadata.liveQuotaEnabledKey(for: providerID) else { return .noSource }
        if !isEnabled(key) { return .networkOff }
        if reportsNoSource { return .noSource }
        // Codex reads local logs when its optional quota probe has nothing; that is not a
        // pending reading, so it joins the no-source line.
        guard ProviderMetadata.showsPendingQuota(for: providerID) else { return .noSource }
        return isSyncing ? .checking : .noReading(reason: reason)
    }

    /// The Quota lens has nothing to show when no row has a live reading or a status line
    /// (a failure to fix or a pause to wait out): every row is a provider with no quota source
    /// or one whose live quota is switched off (also no source until turned on). Then one
    /// empty state with "Add a provider" stands in for all of them, instead of a list of
    /// turned-off rows (issue #96).
    static func lensIsEmpty(_ rows: [(gap: QuotaGap?, hasStatus: Bool)]) -> Bool {
        rows.allSatisfy { row in
            !row.hasStatus && (row.gap == .noSource || row.gap == .networkOff)
        }
    }

    /// Every account says the provider gave it no quota source (Claude with no usage
    /// credentials): the provider joins the "no live quota source" line, not a pending row.
    static func reportsNoSource(_ snapshot: ProviderSnapshot?) -> Bool {
        let statuses = (snapshot?.accounts ?? []).map(\.quotaStatus)
        return !statuses.isEmpty && statuses.allSatisfy { $0 == .noQuotaSource }
    }

    /// The provider's own account status, in words, when it says why there is no reading.
    static func reason(for snapshot: ProviderSnapshot?) -> String? {
        let statuses = (snapshot?.accounts ?? []).map(\.quotaStatus)
        if statuses.contains(.expiredCredentials) { return "sign-in expired" }
        if statuses.contains(.cooldown) { return "rate-limited, will retry" }
        if statuses.contains(.requestFailed) { return "the request failed" }
        if statuses.contains(.noQuotaSource) { return "the provider returned no quota" }
        return nil
    }
}

/// The one status line a provider row shows (issue #96), worded per account status so the
/// state reads with the colour removed. `eligible`, `unknown`, `disabled` and `noQuotaSource`
/// show none: the first three are the normal states, and a provider with no quota source is
/// named on the "No live quota source" line instead.
struct ProviderStatusLine: Equatable {
    enum Action: Equatable {
        /// Opens Settings scrolled to this provider's live-quota and sign-in rows.
        case openSetup
        /// Runs a sync now.
        case retry

        var title: String {
            switch self {
            case .openSetup: return "Open setup"
            case .retry: return "Retry"
            }
        }
    }

    let text: String
    let action: Action?

    /// One line for a row with several accounts: the state that needs the person most wins
    /// (sign-in, then an unreachable provider, then a pause that clears by itself).
    /// `retryAt` is when Tokei next asks; `nil` when it is not known. A time already past
    /// (the sync is overdue) is not named: the line never promises a moment that has gone.
    static func line(
        statuses: [AccountQuotaStatus],
        provider: String,
        retryAt: Date?,
        now: Date = Date(),
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> ProviderStatusLine? {
        if statuses.contains(.expiredCredentials) {
            return ProviderStatusLine(text: "Sign in again", action: .openSetup)
        }
        if statuses.contains(.requestFailed) {
            return ProviderStatusLine(text: "Couldn't reach \(provider)", action: .retry)
        }
        if statuses.contains(.cooldown) {
            guard let retryAt, retryAt > now else { return ProviderStatusLine(text: "Paused, will retry", action: nil) }
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            // Foundation puts a narrow no-break space before "PM"; the row uses a plain one.
            let time = formatter.string(from: retryAt).replacingOccurrences(of: "\u{202F}", with: " ")
            return ProviderStatusLine(text: "Paused until \(time)", action: nil)
        }
        return nil
    }

    /// The row's line from its accounts. A pause names the provider's own deadline (the
    /// latest among paused accounts), never a guess from the app's sync clock. A provider
    /// with no accounts whose whole sync threw (`authStatus == .error`) could not be reached.
    static func line(for snapshot: ProviderSnapshot?, now: Date = Date()) -> ProviderStatusLine? {
        guard let snapshot else { return nil }
        let accounts = snapshot.accounts ?? []
        var statuses = accounts.map(\.quotaStatus)
        if accounts.isEmpty, snapshot.authStatus == .error { statuses = [.requestFailed] }
        return line(
            statuses: statuses,
            provider: snapshot.displayName,
            retryAt: accounts.filter { $0.quotaStatus == .cooldown }.compactMap(\.quotaRetryAt).max(),
            now: now
        )
    }
}

/// Where a figure below high confidence came from (issue #96). High (exact, provider-reported,
/// or counted token by token from local logs) shows nothing; the rest names its source.
enum ConfidenceSource {
    static func caption(_ confidence: MetricConfidence) -> String? {
        switch confidence {
        case .exact, .providerReported, .localParsed: return nil
        case .estimated: return "Estimated from local logs"
        case .unavailable: return "No reading from the provider"
        }
    }

    /// The "today" figure under a tile whose headline is the selected range's total: the
    /// caption says it is today's count that is estimated, not the range's.
    static func todayCaption(_ usage: TokenUsage?) -> String? {
        guard let usage, usage.totalTokens != nil else { return nil }
        switch usage.confidence {
        case .exact, .providerReported, .localParsed, .unavailable: return nil
        case .estimated: return "Today's count estimated from local logs"
        }
    }

    /// A quota gauge below high confidence. No quota is estimated from local logs: an
    /// estimated gauge is the provider's own last reading replayed from a cache (a pause, a
    /// failed request, a sync carried forward). Past the refresh window, name its age.
    /// The compact popover omits the provider name; other surfaces supply it.
    static func quotaCaption(
        _ confidence: MetricConfidence, provider: String = "", observedAt: Date?, now: Date, refreshWindow: TimeInterval
    ) -> String? {
        switch confidence {
        case .exact, .providerReported, .localParsed: return nil
        case .unavailable: return caption(confidence)
        case .estimated:
            let reading = provider.isEmpty ? "Last reading" : "Last reading from \(provider)"
            guard let observedAt, now.timeIntervalSince(observedAt) > refreshWindow else {
                return reading
            }
            return "\(reading), \(SavedAgeCopy.ago(observedAt, now: now))"
        }
    }
}

/// What to do when a provider's sign-in has expired (issue #96): the step that signs in again,
/// named where "Sign in again" › Open setup lands. `nil` when Tokei has no sign-in to point at.
/// `configDirectory` is the failing account's own profile: a profile other than the default
/// one is named in the command, so the step signs in the account that failed.
enum SignInSteps {
    static func text(
        for providerID: ProviderID, configDirectory: String? = nil, home: String = NSHomeDirectory()
    ) -> String? {
        // The failing profile as typed in Terminal, `nil` for the default one.
        let profile = { (defaultName: String) -> String? in
            guard let configDirectory, !configDirectory.isEmpty,
                  configDirectory != (home as NSString).appendingPathComponent(defaultName) else { return nil }
            return configDirectory.hasPrefix(home + "/")
                ? "~/" + shellQuoted(String(configDirectory.dropFirst(home.count + 1)))
                : shellQuoted(configDirectory)
        }
        switch providerID {
        case .codex:
            guard let dir = profile(".codex") else { return "Sign in again: run codex login in Terminal, then Retry." }
            return "Sign in again: run CODEX_HOME=\(dir) codex login in Terminal, then Retry."
        case .gemini: return "Sign in again: run gemini in Terminal and choose Login with Google, then Retry."
        default: return nil
        }
    }

    /// A path as one shell word: plain when every character is safe to type bare, else in
    /// single quotes, so a space or `$(…)` in a profile name cannot change what runs.
    static func shellQuoted(_ path: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./-+,:@")
        guard !path.isEmpty, path.unicodeScalars.allSatisfy(safe.contains) else {
            return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        return path
    }

    /// What the setup Settings opened at says (issue #96): the sign-in step and a Retry while
    /// the provider's sign-in is still expired (or not re-read yet), a plain "signed in" line
    /// once a Retry has read it again.
    static func focusedLine(
        for providerID: ProviderID, name: String, snapshot: ProviderSnapshot?,
        accountID: String? = nil, home: String = NSHomeDirectory()
    ) -> (text: String, needsRetry: Bool)? {
        let accounts = snapshot?.accounts ?? []
        let repaired = accountID.map { id in accounts.first { $0.id == id }?.quotaStatus == .eligible }
            ?? (!accounts.isEmpty && accounts.allSatisfy { $0.quotaStatus == .eligible })
        if repaired {
            return ("Signed in. \(name) is reading quota again.", false)
        }
        guard let steps = text(for: providerID, configDirectory: accountID.flatMap { id in
            accounts.first { $0.id == id }?.configDirectories.first
        } ?? failingDirectory(in: snapshot), home: home) else {
            return nil
        }
        return (steps, true)
    }

    /// The profile of the provider's first account whose sign-in expired.
    static func failingDirectory(in snapshot: ProviderSnapshot?) -> String? {
        snapshot?.accounts?.first { $0.quotaStatus == .expiredCredentials }?.configDirectories.first
    }
}

/// The top `limit` healthy rows, followed by every row with a status line (issue #96).
/// A failure stays reachable without displacing healthy usage. Each group keeps rank order.
enum StatusRows {
    static func keepingFailures<Row>(_ ranked: [Row], limit: Int, hasStatus: (Row) -> Bool) -> [Row] {
        let failing = ranked.indices.filter { hasStatus(ranked[$0]) }
        let healthy = ranked.indices.filter { !hasStatus(ranked[$0]) }.prefix(max(0, limit))
        return (Array(healthy) + failing).map { ranked[$0] }
    }
}

/// An original official asset or a distinct monogram when the published rules do not
/// permit a usable mark at this size. Pure selection covers all provider cases.
enum ProviderIconSource: Equatable {
    case asset(String), monogram(String)
}
extension ProviderMetadata {
    static func iconName(for provider: ProviderID?) -> String {
        switch provider {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .cursor: return "Cursor"
        case .antigravity: return "Antigravity"
        case .cline: return "Cline"
        case .opencode: return "OpenCode"
        case .gemini: return "Gemini"
        case .copilot: return "Copilot"
        case .grok: return "Grok"
        case nil: return "Unknown provider"
        }
    }

    private static let monograms: [ProviderID: String] = [
        .codex: "Cx", .claudeCode: "CC", .cursor: "Cu", .cline: "Cn", .copilot: "Cp",
        .gemini: "Gm", .grok: "Gk", .antigravity: "Ag", .opencode: "Oc"
    ]

    static func iconSource(for provider: ProviderID?, size: CGFloat) -> ProviderIconSource {
        switch provider {
        case .codex where size >= 40: return .asset("provider_openai")
        // At smaller sizes the official 16×20 minimum and clear space cannot fit.
        case .opencode where size >= 40: return .asset("provider_opencode")
        default:
            return .monogram(provider.flatMap { monograms[$0] } ?? "?")
        }
    }
}
