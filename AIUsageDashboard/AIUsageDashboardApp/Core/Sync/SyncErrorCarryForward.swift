import Foundation

/// A provider whose whole sync threw (offline, a crashed parser) comes back from the registry
/// as an empty error snapshot. Publishing that would replace the last good numbers with
/// nothing: the menu-bar count drops and the saved copy is overwritten (issue #96). Instead
/// the last snapshot is kept, with its own (older) sync time so surfaces age it honestly, its
/// accounts marked unreachable, and this sync's error warning.
enum SyncErrorCarryForward {
    /// What `ProviderRegistry` returns when `fetchSnapshot` throws.
    static func isSyncError(_ snapshot: ProviderSnapshot) -> Bool {
        snapshot.authStatus == .error && snapshot.lastSyncedAt == nil
    }

    static func merge(refreshed: [ProviderSnapshot], previous: [ProviderSnapshot], now: Date) -> [ProviderSnapshot] {
        refreshed.map { snapshot in
            guard isSyncError(snapshot),
                  let last = previous.first(where: { $0.providerID == snapshot.providerID }),
                  !isSyncError(last)
            else { return snapshot }
            return carried(last, failure: snapshot, now: now)
        }
    }

    private static func carried(_ last: ProviderSnapshot, failure: ProviderSnapshot, now: Date) -> ProviderSnapshot {
        let aged = SavedSnapshotAging.expiringPastResets(last, now: now)
        return ProviderSnapshot(
            providerID: aged.providerID,
            displayName: aged.displayName,
            authStatus: .error,
            quotaWindows: aged.quotaWindows,
            todayUsage: aged.todayUsage,
            weekUsage: aged.weekUsage,
            monthUsage: aged.monthUsage,
            lifetimeUsage: aged.lifetimeUsage,
            costUsage: aged.costUsage,
            warnings: failure.warnings,
            lastSyncedAt: aged.lastSyncedAt,
            dailyTotals: aged.dailyTotals,
            hourlyTotals: aged.hourlyTotals,
            dailyModelUsage: aged.dailyModelUsage,
            accounts: aged.accounts?.map(unreachable),
            headlineAccountID: aged.headlineAccountID
        )
    }

    /// An account that had a quota source could not be reached this time; one that was
    /// switched off or never had a source keeps saying so.
    private static func unreachable(_ account: ProviderAccountUsage) -> ProviderAccountUsage {
        let keeps: Set<AccountQuotaStatus> = [.disabled, .noQuotaSource, .expiredCredentials]
        return ProviderAccountUsage(
            id: account.id,
            accountID: account.accountID,
            selector: account.selector,
            label: account.label,
            quotaWindows: account.quotaWindows,
            todayUsage: account.todayUsage,
            dailyTotals: account.dailyTotals,
            configDirectories: account.configDirectories,
            unreadableDirectories: account.unreadableDirectories,
            quotaStatus: keeps.contains(account.quotaStatus) ? account.quotaStatus : .requestFailed,
            quotaStatusDetail: account.quotaStatusDetail,
            quotaRetryAt: nil
        )
    }
}
