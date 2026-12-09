import Foundation
import AIUsageDashboardCore

/// The popover reads this presentation from the live model on every redraw. Keeping the
/// reading selection here lets tests exercise the same boundary as the view, without
/// inspecting Swift source or freezing a reading when the panel first appears.
struct PopoverFreshness {
    let isStale: Bool
    let line: String?

    @MainActor
    init(viewModel: DashboardViewModel, now: Date, lowPower: Bool,
         refreshingAfterUpdate: Bool, completedAt: Date?) {
        let dataAt = viewModel.showingSavedSnapshots
            ? viewModel.savedSnapshotsDate
            : SavedAgeCopy.dataAt(lastSyncedAt: viewModel.lastSyncedAt,
                snapshots: viewModel.snapshots.filter { !ProviderVisibility.isHidden($0.providerID) })
        isStale = SavedAgeCopy.isStale(dataAt: dataAt, showingSaved: viewModel.showingSavedSnapshots,
            now: now, refreshWindow: SavedAgeCopy.refreshWindow(lowPower: lowPower))
        line = SavedAgeCopy.refreshLine(dataAt: dataAt, now: now, updating: viewModel.isLoading,
            refreshingAfterUpdate: refreshingAfterUpdate, completedAt: completedAt)
    }
}

