import Foundation

// See the note in MCPServer.swift: set only on this file's copy in the test bundle.
#if TOKEI_CLI_TESTS
import AIUsageDashboardCore
#endif

/// Renders an `AgentSnapshot` as a readable, monospace-friendly table for humans and
/// Bash-capable agents (`tokei status`).
enum StatusFormatting {
    private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func table(for snapshot: AgentSnapshot, advice: String? = nil) -> String {
        var lines: [String] = []
        lines.append("Tokei — agent usage snapshot (schema v\(snapshot.schemaVersion))")
        lines.append(headerLine(for: snapshot))
        if let advice { lines.append(advice) }
        if let aggregate = snapshot.aggregateUtilizationPercent {
            lines.append("Aggregate utilization: \(percent(aggregate))%")
        } else {
            lines.append("Aggregate utilization: n/a (no provider reported quota)")
        }
        let paid = snapshot.paidCapacityUsed?.usedPercent.map { "\(percent($0))%" } ?? "unknown"
        lines.append("Paid plans used this week: \(paid)")
        lines.append("")
        lines.append(contentsOf: providerRows(for: snapshot))
        if let recommendation = snapshot.recommendation {
            lines.append("")
            lines.append(contentsOf: recommendationLines(recommendation))
        }
        return lines.joined(separator: "\n")
    }

    /// Freshness line — never silent about staleness (issue §4).
    private static func headerLine(for snapshot: AgentSnapshot) -> String {
        let generated = iso.string(from: snapshot.generatedAt)
        let age = snapshot.ageSeconds.map(humanAge(seconds:)) ?? "unknown age"
        if snapshot.stale == true {
            return "Generated: \(generated)  ⚠︎ STALE — \(age) old; Tokei may not be running"
        }
        return "Generated: \(generated)  (\(age) ago)"
    }

    private static func providerRows(for snapshot: AgentSnapshot) -> [String] {
        let headers = ["PROVIDER", "WINDOW", "USED%", "RESETS", "CONF", "SOURCE"]

        var rows: [[String]] = []
        for provider in snapshot.providers {
            if provider.windows.isEmpty {
                rows.append([provider.displayName, "—", "—", "—", "—", tokensNote(provider)])
            } else {
                for (index, window) in provider.windows.enumerated() {
                    rows.append([
                        index == 0 ? provider.displayName : "",
                        window.type,
                        "\(percent(window.usedPercent))%",
                        window.resetsAt.map(resetColumn(from:)) ?? "—",
                        window.confidence,
                        window.source
                    ])
                }
                // Quota rows carry no token count; show today's (and cache reads) on their own row.
                if provider.tokensToday != nil {
                    rows.append(["", "tokens", "—", "—", "—", tokensNote(tokensToday: provider.tokensToday)
                        + cacheReadNote(provider.cacheReadTokensToday)])
                }
            }
            rows.append(contentsOf: accountRows(for: provider))
        }

        if rows.isEmpty { return ["(no providers reported)"] }

        let widths = columnWidths(headers: headers, rows: rows)
        var out = [formatRow(headers, widths: widths)]
        out.append(contentsOf: rows.map { formatRow($0, widths: widths) })
        return out
    }

    private static func recommendationLines(_ recommendation: AgentRecommendation) -> [String] {
        var summary = "Recommendation:"
        if let routeTo = recommendation.routeTo {
            summary += " route to \(routeTo)"
        } else {
            summary += " no clear routing target"
        }
        if !recommendation.avoid.isEmpty {
            summary += "; avoid \(recommendation.avoid.joined(separator: ", "))"
        }
        return [summary, "  \(recommendation.plainReason)"]
    }

    private static func tokensNote(_ provider: AgentProvider) -> String {
        noQuotaNote(tokensToday: provider.tokensToday) + cacheReadNote(provider.cacheReadTokensToday)
    }

    /// Cache reads sit on their own, never folded into the headline count (issue #80).
    static func cacheReadNote(_ cacheReads: Int?) -> String {
        guard let cacheReads, cacheReads > 0 else { return "" }
        return " · \(cacheReads) cache reads"
    }

    /// D7: text status must expose the same account breakdown as JSON/MCP. Account
    /// rows sit directly beneath their provider and use only the existing public shape.
    private static func accountRows(for provider: AgentProvider) -> [[String]] {
        guard let accounts = provider.accounts else { return [] }

        return accounts.flatMap { account in
            let label = "  ↳ \(account.label)"
            if account.windows.isEmpty {
                return [[label, "—", "—", "—", "—", noQuotaNote(for: account)]]
            }

            return account.windows.enumerated().map { index, window in
                var source = window.source
                if index == 0 {
                    source += " · \(tokensNote(tokensToday: account.tokensToday))"
                }
                return [
                    index == 0 ? label : "",
                    window.type,
                    "\(percent(window.usedPercent))%",
                    window.resetsAt.map(resetColumn(from:)) ?? "—",
                    window.confidence,
                    source
                ]
            }
        }
    }

    private static func noQuotaNote(tokensToday: Int?) -> String {
        "no quota window · \(tokensNote(tokensToday: tokensToday))"
    }

    private static func noQuotaNote(for account: AgentAccount) -> String {
        guard let quota = account.quota else {
            return noQuotaNote(tokensToday: account.tokensToday)
        }
        let reason = quota.plainReasonCode.map { " (\($0))" } ?? ""
        return "quota \(quota.status)\(reason) · \(tokensNote(tokensToday: account.tokensToday))"
    }

    private static func tokensNote(tokensToday: Int?) -> String {
        tokensToday.map { "\($0) tok today" } ?? "tokens today unavailable"
    }

    // MARK: - Column layout

    private static func columnWidths(headers: [String], rows: [[String]]) -> [Int] {
        var widths = headers.map { $0.count }
        for row in rows {
            for (index, cell) in row.enumerated() where index < widths.count {
                widths[index] = max(widths[index], cell.count)
            }
        }
        return widths
    }

    private static func formatRow(_ cells: [String], widths: [Int]) -> String {
        cells.enumerated()
            .map { index, cell in
                let width = index < widths.count ? widths[index] : cell.count
                // Last column isn't padded, to avoid trailing whitespace.
                return index == cells.count - 1 ? cell : cell.padding(toLength: width, withPad: " ", startingAt: 0)
            }
            .joined(separator: "  ")
    }

    // MARK: - Value formatting

    private static func percent(_ value: Double) -> Int { Int(value.rounded()) }

    private static func resetColumn(from date: Date) -> String {
        let delta = date.timeIntervalSinceNow
        guard delta > 0 else { return "now" }
        return AgentSnapshot.compactDuration(delta)
    }

    static func humanAge(seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86400 { return "\(seconds / 3600)h" }
        return "\(seconds / 86400)d"
    }
}

/// One terminal screen; account identities stay in JSON, never in the human summary.
enum BurnFormatting {
    static func render(_ snapshot: AgentSnapshot, now: Date) -> String {
        var lines = ["Use it or lose it"]
        if snapshot.stale == true || snapshot.generatedAt > now.addingTimeInterval(60) {
            lines.append("Saved data is out of date. Open Tokei to refresh before choosing work.")
        } else {
            let windows = snapshot.burn?.opportunities(asOf: now) ?? []
            if windows.isEmpty { lines.append("No fresh plan windows are expiring with plenty left.") }
            lines += windows.prefix(8).map { $0.advice(asOf: now) }
            if windows.count > 8 { lines.append("\(windows.count - 8) more windows; use get_burn_opportunities for all of them.") }
        }
        if let streak = snapshot.burn?.streak {
            lines.append("Streak: \(streak.current) days · \(streak.todayHit ? "today's goal hit" : "today's goal still open")")
        }
        if let today = snapshot.burn?.today {
            var line = "Today: " + (today.valueUSD.map { String(format: "$%.2f API-equivalent value", $0) } ?? "value unavailable")
            if let goal = today.goal {
                line += goal.unit == "usd" ? String(format: " · goal $%.2f", goal.target)
                    : String(format: " · goal %.0f tokens", goal.target)
            }
            if let progress = today.progress { line += String(format: " · %.0f%%", progress * 100) }
            lines.append(line)
        }
        lines.append("Use capacity already in your plan. Never buy credits or overage to burn it.")
        return lines.joined(separator: "\n")
    }
}
