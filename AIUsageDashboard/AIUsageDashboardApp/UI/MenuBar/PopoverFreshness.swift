import Foundation
import AIUsageDashboardCore

/// The popover reads this presentation from the live model on every redraw. Keeping the
/// reading selection here lets tests exercise the same boundary as the view, without
/// inspecting Swift source or freezing a reading when the panel first appears.
struct PopoverFreshness {
    /// One display tick lets the scheduled refresh deliver its replacement at the interval
    /// boundary. This is bounded: a slow or failed sync still becomes stale on the next tick.
    static let clockInterval: TimeInterval = 15

    let isStale: Bool
    let line: String?

    @MainActor
    init(viewModel: DashboardViewModel, now: Date, lowPower: Bool,
         refreshingAfterUpdate: Bool, completedAt: Date?) {
        let dataAt = viewModel.showingSavedSnapshots
            ? viewModel.savedSnapshotsDate
            : SavedAgeCopy.dataAt(lastSyncedAt: viewModel.lastSyncedAt,
                snapshots: viewModel.snapshots.filter { !ProviderVisibility.isHidden($0.providerID) })
        let refreshWindow = SavedAgeCopy.refreshWindow(lowPower: lowPower) + Self.clockInterval
        isStale = SavedAgeCopy.isStale(dataAt: dataAt, showingSaved: viewModel.showingSavedSnapshots,
            now: now, refreshWindow: refreshWindow)
        line = SavedAgeCopy.refreshLine(dataAt: dataAt, now: now, updating: viewModel.isLoading,
            refreshingAfterUpdate: refreshingAfterUpdate, completedAt: completedAt,
            showingSaved: viewModel.showingSavedSnapshots, refreshWindow: refreshWindow)
    }
}

func popoverRefreshingAfterUpdate(_ isRefreshing: Bool) -> Bool {
    #if DEBUG
    if DemoFixture.proofCacheUpgrade() { return true }
    #endif
    return isRefreshing
}
