import Foundation

#if TOKEI_CLI_TESTS || TOKEI_APP_INTENTS
import AIUsageDashboardCore
#endif

struct RouteOutput: Encodable {
    let generatedAt: Date
    let stale: Bool
    let status: String
    let rows: [AgentRouteRow]
    let unknown: [AgentRouteUnknown]
    let advice: String
    var goingToWaste: [AgentWasteWindow] = []
    struct ParallelPlan: Encodable {
        let rowIDs: [String]
        let unassigned: Int
    }
    var parallel: ParallelPlan?

    // Reuse ranked, sanitized rows. A label is not an account selector, so never
    // assume two labels for the same provider imply independent worker capacity.
    mutating func planParallelWork(_ workers: Int) {
        var seen = Set<String>()
        var ids: [String] = []
        if !stale && status == "ready" {
            for row in rows where row.disposition == "ready" && seen.insert(row.provider).inserted {
                ids.append(row.id)
                if ids.count == workers { break }
            }
        }
        parallel = ParallelPlan(rowIDs: ids, unassigned: workers - ids.count)
    }

    // Keep the render clock out of the machine-readable contract.
    var evaluatedAt: Date? = nil

    private enum CodingKeys: String, CodingKey {
        case generatedAt, stale, status, rows, unknown, advice, parallel
        case goingToWaste = "going_to_waste"
    }

    var exitCode: Int32 { status == "ready" ? 0 : status == "exhausted" ? 1 : 69 }
}

enum RouteFormatting {
    /// The read-only App Intent consumes the same saved decision, expiry checks
    /// and first sentence as `tokei route`; it never refreshes or ranks plans.
    static func answer(reader: SnapshotReader = SnapshotReader()) -> String {
        guard let snapshot = try? reader.read() else { return reader.missingSnapshotAdvice() }
        return summary(output(snapshot, now: reader.now(), appIsRunning: reader.appIsRunning))
    }

    static func output(_ snapshot: AgentSnapshot, now: Date, provider: String? = nil,
                       appIsRunning: () -> Bool? = SnapshotReader.releaseAppIsRunning,
                       stripLabelControls: Bool = false) -> RouteOutput {
        let route = snapshot.route
        let stale = snapshot.stale == true || snapshot.isStale(asOf: now)
            || snapshot.generatedAt > now.addingTimeInterval(60)
            || route.map { now.timeIntervalSince($0.generatedAt) > AgentSnapshot.stalenessThreshold
                || $0.generatedAt > now.addingTimeInterval(60) } == true
        var rows: [AgentRouteRow] = []
        var unknown = (route?.unknown ?? []).enumerated().compactMap { index, row -> AgentRouteUnknown? in
            guard SnapshotReader.providerIDs.contains(row.provider), provider == nil || row.provider == provider else { return nil }
            return AgentRouteUnknown(id: "\(row.provider):unknown:\(index)", provider: row.provider,
                                     accountLabel: plainAccount(row.accountLabel), reason: "A fresh, confirmed plan reading is unavailable.")
        }
        for (index, row) in (route?.rows ?? []).enumerated() {
            guard SnapshotReader.providerIDs.contains(row.provider), provider == nil || row.provider == provider else { continue }
            guard !stale, row.validUntil > now, row.resetAt.map({ $0 > now }) ?? true,
                  row.expiringAt.map({ $0 > now }) ?? true,
                  ["session", "fiveHour", "daily", "weekly", "monthly", "perModel"].contains(row.windowType),
                  row.remainingPercent.isFinite, (0...100).contains(row.remainingPercent),
                  ["ready", "avoid"].contains(row.disposition) else {
                unknown.append(AgentRouteUnknown(id: "\(row.provider):expired:\(index)", provider: row.provider,
                                                accountLabel: plainAccount(row.accountLabel), reason: "The saved plan decision has expired."))
                continue
            }
            let disposition = row.remainingPercent <= 15 ? "avoid" : row.disposition
            rows.append(AgentRouteRow(id: "\(row.provider):\(index + 1)", provider: row.provider,
                                      providerName: providerName(row.provider),
                                      accountLabel: plainAccount(row.accountLabel, stripControls: stripLabelControls),
                                      windowType: row.windowType,
                                      windowLabel: row.windowLabel.flatMap { AgentBurnWindow.isPlainLabel($0) ? $0 : nil },
                                      remainingPercent: row.remainingPercent, resetAt: row.resetAt,
                                      secondsToReset: row.resetAt.map { max(0, $0.timeIntervalSince(now)) },
                                      paceState: row.paceState.flatMap { ["ahead", "onPace", "behind"].contains($0) ? $0 : nil },
                                      disposition: disposition,
                                      reason: reason(disposition: disposition, remainingPercent: row.remainingPercent,
                                                     expiringAt: row.expiringAt, paceState: row.paceState, now: now),
                                      validUntil: row.validUntil, expiringAt: row.expiringAt))
        }
        let (status, advice) = decision(rows: rows, unknown: unknown, stale: stale, route: route, provider: provider)
        let message = stale ? SnapshotReader.staleAdvice(generatedAt: route?.generatedAt ?? snapshot.generatedAt,
                                                        now: now, appIsRunning: appIsRunning) : advice
        return RouteOutput(generatedAt: route?.generatedAt ?? snapshot.generatedAt, stale: stale,
                           status: status, rows: rows, unknown: unknown, advice: message,
                           goingToWaste: wasteWindows(route, stale: stale, now: now, provider: provider),
                           evaluatedAt: now)
    }

    private static func decision(rows: [AgentRouteRow], unknown: [AgentRouteUnknown], stale: Bool,
                                 route: AgentRoute?, provider: String?) -> (String, String) {
        let status: String
        let advice: String
        if let first = rows.first, first.disposition == "ready" {
            status = "ready"
            advice = "Send the next task to \(name(first)). \(first.reason)"
        } else if !rows.isEmpty, unknown.isEmpty {
            status = "exhausted"
            advice = "Avoid these plans until capacity resets."
        } else {
            status = "unavailable"
            if !stale, route != nil, let provider, rows.isEmpty, unknown.isEmpty {
                advice = "\(providerName(provider)) has no flat-rate plan to route to."
            } else {
                advice = stale ? SnapshotReader.staleRefreshAdvice
                    : "No fresh plan recommendation is available. Refresh Tokei before routing work."
            }
        }
        return (status, advice)
    }

    private static func wasteWindows(_ route: AgentRoute?, stale: Bool, now: Date,
                                     provider: String?) -> [AgentWasteWindow] {
        return stale ? [] : (route?.goingToWaste ?? []).compactMap { window -> AgentWasteWindow? in
            let age = now.timeIntervalSince(window.observedAt)
            let untilReset = window.resetAt.timeIntervalSince(now)
            guard SnapshotReader.providerIDs.contains(window.provider), provider == nil || window.provider == provider,
                  ["session", "fiveHour", "daily", "weekly", "monthly"].contains(window.windowType),
                  window.unusedPercent.isFinite, (40...100).contains(window.unusedPercent),
                  age >= 0, age < 1_800, untilReset > 0, untilReset <= 7 * 86_400 else { return nil }
            return AgentWasteWindow(provider: window.provider, accountLabel: plainAccount(window.accountLabel),
                                    windowType: window.windowType,
                                    windowLabel: window.windowLabel.flatMap {
                                        AgentBurnWindow.isPlainLabel($0) ? $0 : nil
                                    },
                                    unusedPercent: window.unusedPercent, resetAt: window.resetAt,
                                    observedAt: window.observedAt)
        }
    }

    static func render(_ output: RouteOutput) -> String {
        let rows = Array(output.rows.prefix(8))
        let countdowns = rows.map { $0.secondsToReset.map(countdown) }
        var lines = [summary(output)]
        for (row, remaining) in zip(rows, countdowns) {
            let reset = remaining.map { "resets in \($0)" } ?? "reset unknown"
            var details = ["\(name(row)): \(Int(row.remainingPercent.rounded()))% left", windowName(row), reset, paceName(row.paceState)]
            if row.disposition == "avoid" { details.append("avoid") }
            lines.append(details.joined(separator: " · "))
        }
        for row in output.unknown.prefix(4) {
            let account = row.accountLabel.map { " (\($0))" } ?? ""
            lines.append("\(providerName(row.provider))\(account): unknown")
        }
        if output.rows.count > 8 || output.unknown.count > 4 { lines.append("Use --json for every plan.") }
        if !output.goingToWaste.isEmpty, let now = output.evaluatedAt {
            let windows = output.goingToWaste.map { window in
                let account = window.accountLabel.map { " (\($0))" } ?? ""
                let label = window.windowLabel ?? (window.windowType == "fiveHour" ? "5-hour" : window.windowType)
                return "\(providerName(window.provider))\(account) \(label): "
                    + "\(Int(window.unusedPercent.rounded()))% unused, "
                    + "resets in \(countdown(window.resetAt.timeIntervalSince(now)))"
            }
            lines.append("Going to waste: " + windows.joined(separator: "; "))
        }
        return lines.joined(separator: "\n")
    }

    private static func summary(_ output: RouteOutput) -> String {
        var advice = output.advice
        if output.status == "ready", let first = output.rows.first,
           let expiringAt = first.expiringAt, let now = output.evaluatedAt {
            // The deciding window and the expiring window can differ. When they
            // are the same, reuse the row's countdown rather than a saved reason.
            let seconds = expiringAt == first.resetAt ? first.secondsToReset ?? expiringAt.timeIntervalSince(now)
                : expiringAt.timeIntervalSince(now)
            let remaining = countdown(seconds)
            advice = "Send the next task to \(name(first)). Use this plan before unused capacity resets in \(remaining)."
        }
        return advice
    }

    static func short(_ output: RouteOutput) -> String? {
        guard !output.stale, let row = output.rows.first(where: { $0.disposition == "ready" }) else { return nil }
        let reset = row.secondsToReset.map { ", " + countdown($0).replacingOccurrences(of: " ", with: "") } ?? ""
        let suffix = " \(Int(row.remainingPercent.rounded()))% unused" + reset
        let provider = providerName(row.provider)
        let room = max(0, 40 - provider.count - suffix.count - 3)
        let account = row.accountLabel.map { " (\($0.prefix(room)))" } ?? ""
        return provider + account + suffix
    }

    static func statusLine(_ snapshot: AgentSnapshot, now: Date) -> String? {
        guard let window = output(snapshot, now: now, appIsRunning: { nil }).goingToWaste
            .first(where: { $0.provider != "claude_code" }) else { return nil }
        let suffix = ": \(Int(window.unusedPercent.rounded()))% unused, resets in "
            + "\(countdown(window.resetAt.timeIntervalSince(now))) · tokei start"
        let name = providerName(window.provider) + (window.accountLabel.map { " (\($0))" } ?? "")
        return String(name.prefix(max(0, 59 - suffix.count))) + suffix
    }

    static func countdown(_ seconds: TimeInterval) -> String {
        guard seconds > 0 else { return "now" }
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 48 { return "\(hours) h" }
        return "\(hours / 24) d"
    }

    private static func reason(disposition: String, remainingPercent: Double, expiringAt: Date?, paceState: String?, now: Date) -> String {
        if disposition == "avoid" {
            return "Avoid this plan because only \(Int(remainingPercent.rounded()))% remains in its tightest window."
        }
        if let expiringAt {
            return "Use this plan before unused capacity resets in \(AgentSnapshot.compactDuration(expiringAt.timeIntervalSince(now)))."
        }
        if paceState == "behind" { return "This plan has room to spare relative to its pace." }
        return "This plan has \(Int(remainingPercent.rounded()))% left in its tightest window."
    }

    private static func windowName(_ row: AgentRouteRow) -> String {
        if let label = row.windowLabel, !["session", "fiveHour", "daily", "weekly", "monthly", "perModel"].contains(label) {
            return label
        }
        switch row.windowType {
        case "fiveHour": return "5-hour window"
        case "session": return "session window"
        case "daily": return "daily window"
        case "weekly": return "weekly window"
        case "monthly": return "monthly window"
        default: return "model window"
        }
    }

    private static func paceName(_ state: String?) -> String {
        switch state {
        case "behind": return "under pace"
        case "onPace": return "on pace"
        case "ahead": return "ahead of pace"
        default: return "pace unknown"
        }
    }

    private static func name(_ row: AgentRouteRow) -> String {
        row.providerName + (row.accountLabel.map { " (\($0))" } ?? "")
    }

    private static func plainAccount(_ label: String?, stripControls: Bool = false) -> String? {
        label.map {
            let value = stripControls
                ? String($0.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }) : $0
            return AgentBurnWindow.isPlainLabel(value) && !value.contains("/") ? value : "account"
        }
    }

    private static func providerName(_ id: String) -> String {
        switch id {
        case "claude_code": return "Claude Code"
        case "codex": return "Codex"
        case "cursor": return "Grok Build"
        case "antigravity": return "Antigravity"
        case "cline": return "Cline"
        case "opencode": return "opencode"
        case "gemini": return "Gemini"
        case "copilot": return "Copilot"
        case "grok": return "Grok"
        default: return "Unknown agent"
        }
    }
}
