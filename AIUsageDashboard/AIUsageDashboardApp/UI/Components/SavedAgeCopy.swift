import Foundation
import AIUsageDashboardCore

/// Words for numbers shown from the last run's saved snapshot, before the first live sync
/// lands: an honest age ("Saved 8 days ago · updating…") and the day the saved "today"
/// figures belong to. Pure (Foundation only) so the Core test bundle compiles it.
enum SavedAgeCopy {
    /// "just now", "4 min ago", "3 h ago", "1 day ago", "8 days ago".
    static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) h ago" }
        let days = hours / 24
        return days == 1 ? "1 day ago" : "\(days) days ago"
    }

    /// How often the app syncs on its own (`SyncEngine.startAutoSync`: 5 min, 30 min in Low
    /// Power Mode).
    static func refreshWindow(lowPower: Bool) -> TimeInterval { lowPower ? 1800 : 300 }

    /// Numbers older than one refresh window are stale. So are an earlier run's saved
    /// numbers before a live sync lands (an offline relaunch shows them marked at once),
    /// and numbers with no time at all: an unknown age is not a fresh one.
    static func isStale(dataAt: Date?, showingSaved: Bool = false, now: Date, refreshWindow: TimeInterval) -> Bool {
        guard let dataAt, !showingSaved else { return true }
        return now.timeIntervalSince(dataAt) > refreshWindow
    }

    /// When the numbers on screen were read. Pass only the providers on screen: a hidden
    /// provider's old reading must not dim the visible ones. A sync that lands can still carry
    /// older numbers: a targeted sync (one provider's files changed) leaves the others at their
    /// own sync time, a provider whose sync threw keeps its last snapshot (with that snapshot's
    /// own sync time), one that was paused or unreachable serves its cached quota, and Claude
    /// Code's client answers from its own cache between requests. Each keeps the time it was
    /// really read, and the oldest wins, so a sync never passes older numbers off as fresh.
    /// Expired sign-ins name carried quota age on the gauge itself. A quota with no number
    /// or whose reset has passed cannot age fresh counts elsewhere on the screen.
    static func dataAt(lastSyncedAt: Date?, snapshots: [ProviderSnapshot]) -> Date? {
        let fallbacks: Set<AccountQuotaStatus> = [.cooldown, .requestFailed]
        let synced = snapshots.compactMap(\.lastSyncedAt)
        let latestSync = lastSyncedAt ?? synced.max()
        let cached = snapshots
            .flatMap { $0.accounts ?? [] }
            .filter { fallbacks.contains($0.quotaStatus) || servesItsOwnCache($0) }
            .flatMap(\.quotaWindows)
            .filter { window in
                guard window.used != nil, window.confidence != .unavailable else { return false }
                if let reset = window.resetAt, let latestSync, reset <= latestSync { return false }
                return true
            }
            .compactMap(\.observedAt)
        guard let oldest = (cached + synced).min() else { return lastSyncedAt }
        return lastSyncedAt.map { min($0, oldest) } ?? oldest
    }

    /// Claude Code's quota client answers from a cache younger than its fresh-cache interval
    /// without asking Anthropic, still `eligible`; the reading keeps its own time.
    private static func servesItsOwnCache(_ account: ProviderAccountUsage) -> Bool {
        account.quotaStatus == .eligible
            && account.quotaWindows.contains { $0.providerID == .claudeCode && $0.confidence == .providerReported }
    }

    /// The popover header while its numbers are stale: "Updated 12 min ago".
    static func updatedLine(dataAt: Date?, now: Date) -> String {
        dataAt.map { "Updated \(ago($0, now: now))" } ?? "Not updated yet"
    }

    /// Refresh work is explicit; fresh idle numbers need no extra line. Keep the
    /// completion for five seconds only when a visible refresh supplied its completion
    /// time. A newer reading alone is a silent refresh, not something to announce.
    static func refreshLine(
        dataAt: Date?, now: Date, updating: Bool, refreshingAfterUpdate: Bool, completedAt: Date? = nil
    ) -> String? {
        if refreshingAfterUpdate { return "Refreshing after update…" }
        if updating { return "Updating…" }
        guard let dataAt else { return "Not updated yet" }
        let age = max(0, now.timeIntervalSince(dataAt))
        if age > 300 { return updatedLine(dataAt: dataAt, now: now) }
        guard let completedAt else { return nil }
        let completionAge = max(0, now.timeIntervalSince(completedAt))
        return completionAge < 5 ? "Updated just now" : nil
    }

    /// The status-strip line while saved numbers are on screen.
    static func statusLine(savedAt: Date?, updating: Bool, now: Date) -> String {
        let saved = savedAt.map { "Saved \(ago($0, now: now))" } ?? "Saved earlier"
        return updating ? "\(saved) · updating…" : saved
    }

    /// Which day a saved "today" figure describes: "today", or "on Tue 20 Oct" when the
    /// snapshot was saved on an earlier day (its "today" is that day, not this one).
    static func dayPhrase(savedAt: Date?, now: Date, calendar: Calendar = .current) -> String {
        guard let savedAt, !calendar.isDate(savedAt, inSameDayAs: now) else { return "today" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = calendar.locale ?? .current
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEEdMMM")
        return "on \(formatter.string(from: savedAt))"
    }

    /// One popover Tokens row: the agent's figure for today, or "—" while the numbers on screen
    /// are an earlier day's (a row has no room to name that day), and what VoiceOver says.
    static func todayRow(name: String, tokens: Int?, todayIsUnknown: Bool) -> (value: String, spoken: String) {
        guard !todayIsUnknown else { return ("—", "\(name), today's tokens not known yet") }
        let value = TokenFormatter.format(tokens)
        return (value, "\(name), \(value) tokens today")
    }
}

/// Presentation state belongs to one open popover, not the shared sync clock. Keep
/// its age stable across silent updates, and acknowledge only progress shown here.
struct PopoverRefreshFeedback {
    private(set) var dataAt: Date?
    private(set) var completedAt: Date?
    private var showedProgress = false

    init(dataAt: Date? = nil) { self.dataAt = dataAt }

    mutating func observe(updating: Bool, refreshingAfterUpdate: Bool, dataAt: Date?, now: Date) {
        if updating || refreshingAfterUpdate {
            showedProgress = true
            completedAt = nil
        } else if showedProgress {
            self.dataAt = dataAt
            completedAt = now
            showedProgress = false
        }
    }
}
