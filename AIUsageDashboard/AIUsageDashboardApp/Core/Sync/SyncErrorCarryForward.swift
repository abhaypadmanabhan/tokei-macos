import Foundation

/// A provider whose whole sync threw (offline, a crashed parser) comes back from the registry
/// as an empty error snapshot. Publishing that would replace the last good numbers with
/// nothing: the menu-bar count drops and the saved copy is overwritten (issue #96). Instead
/// the last snapshot is kept, with its own (older) sync time so surfaces age it honestly, its
/// accounts marked unreachable, and this sync's error warning. Its quota becomes the
/// provider's last reading (`.estimated`, never a current official one, so the CLI/MCP helper
/// and burn nudges do not treat it as live), and a "today" count from an earlier day is dropped
/// (it describes that day, not this one).
enum SyncErrorCarryForward {
    /// What `ProviderRegistry` returns when `fetchSnapshot` throws.
    static func isSyncError(_ snapshot: ProviderSnapshot) -> Bool {
        snapshot.authStatus == .error && snapshot.lastSyncedAt == nil
    }

    static func isFailure(_ snapshot: ProviderSnapshot) -> Bool {
        isSyncError(snapshot) || (snapshot.accounts ?? []).contains {
            [.requestFailed, .cooldown, .expiredCredentials].contains($0.quotaStatus)
        }
    }

    static func merge(
        refreshed: [ProviderSnapshot], previous: [ProviderSnapshot], now: Date, calendar: Calendar = .current
    ) -> [ProviderSnapshot] {
        refreshed.map { snapshot in
            guard isFailure(snapshot),
                  let last = previous.first(where: { $0.providerID == snapshot.providerID }),
                  !isSyncError(last)
            else { return snapshot }
            return carried(last, failure: snapshot, now: now, calendar: calendar)
        }
    }

    private static func carried(
        _ last: ProviderSnapshot, failure: ProviderSnapshot, now: Date, calendar: Calendar
    ) -> ProviderSnapshot {
        let aged = SavedSnapshotAging.expiringPastResets(last, now: now)
        let sameDay = aged.lastSyncedAt.map { calendar.isDate($0, inSameDayAs: now) } ?? false
        let lastReading = { (window: QuotaWindow) in Self.lastReading(window, syncedAt: aged.lastSyncedAt) }
        return ProviderSnapshot(
            providerID: aged.providerID,
            displayName: aged.displayName,
            authStatus: failure.authStatus,
            quotaWindows: failure.quotaWindows.isEmpty ? aged.quotaWindows.map(lastReading) : failure.quotaWindows,
            todayUsage: failure.todayUsage.totalTokens != nil
                ? failure.todayUsage : (sameDay ? aged.todayUsage : .unavailable),
            weekUsage: failure.weekUsage.totalTokens != nil ? failure.weekUsage : aged.weekUsage,
            monthUsage: failure.monthUsage ?? aged.monthUsage,
            lifetimeUsage: failure.lifetimeUsage ?? aged.lifetimeUsage,
            costUsage: failure.costUsage ?? aged.costUsage,
            warnings: failure.warnings,
            // Account-state failures can still contain freshly parsed local counts. Only
            // a sync that threw or a carried today count keeps the old time; quota ages separately.
            lastSyncedAt: isSyncError(failure)
                || (failure.todayUsage.totalTokens == nil && sameDay && aged.todayUsage.totalTokens != nil)
                ? aged.lastSyncedAt : failure.lastSyncedAt,
            dailyTotals: failure.dailyTotals ?? aged.dailyTotals,
            hourlyTotals: failure.hourlyTotals ?? aged.hourlyTotals,
            dailyModelUsage: failure.dailyModelUsage ?? aged.dailyModelUsage,
            accounts: failure.accounts?.map { current in
                guard let previous = aged.accounts?.first(where: { $0.id == current.id }) else { return current }
                return unreachable(previous, failure: current, sameDay: sameDay, lastReading: lastReading)
            } ?? aged.accounts?.map { unreachable($0, sameDay: sameDay, lastReading: lastReading) },
            headlineAccountID: aged.headlineAccountID,
            availability: failure.availability
        )
    }

    /// The provider's reading, kept with the time it was taken and marked as a replay.
    private static func lastReading(_ window: QuotaWindow, syncedAt: Date?) -> QuotaWindow {
        guard window.confidence != .unavailable else { return window }
        return QuotaWindow(
            providerID: window.providerID, type: window.type, used: window.used, limit: window.limit,
            remaining: window.remaining, resetAt: window.resetAt, confidence: .estimated, source: window.source,
            label: window.label, bucketKey: window.bucketKey, observedAt: window.observedAt ?? syncedAt,
            windowDuration: window.windowDuration
        )
    }

    /// An account that had a quota source could not be reached this time; one that was
    /// switched off or never had a source keeps saying so.
    private static func unreachable(
        _ account: ProviderAccountUsage, failure: ProviderAccountUsage? = nil,
        sameDay: Bool, lastReading: (QuotaWindow) -> QuotaWindow
    ) -> ProviderAccountUsage {
        let keeps: Set<AccountQuotaStatus> = [.disabled, .noQuotaSource, .expiredCredentials]
        return ProviderAccountUsage(
            id: account.id,
            accountID: account.accountID,
            selector: account.selector,
            label: account.label,
            quotaWindows: failure.flatMap { $0.quotaWindows.isEmpty ? nil : $0.quotaWindows }
                ?? account.quotaWindows.map(lastReading),
            todayUsage: failure.flatMap { $0.todayUsage.totalTokens == nil ? nil : $0.todayUsage }
                ?? (sameDay ? account.todayUsage : .unavailable),
            dailyTotals: account.dailyTotals,
            configDirectories: account.configDirectories,
            unreadableDirectories: account.unreadableDirectories,
            quotaStatus: failure?.quotaStatus
                ?? (keeps.contains(account.quotaStatus) ? account.quotaStatus : .requestFailed),
            quotaStatusDetail: failure?.quotaStatusDetail ?? account.quotaStatusDetail,
            quotaRetryAt: failure?.quotaRetryAt
        )
    }
}
