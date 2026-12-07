import Foundation

/// Refresh completion feedback for VoiceOver. Failed providers must not be announced as synced.
public enum SyncAnnouncement {
    public static func text(errorMessage: String?, snapshots: [ProviderSnapshot]) -> String {
        if errorMessage != nil { return "Sync failed" }
        let failed = snapshots.filter { snapshot in
            snapshot.authStatus == .error || snapshot.warnings.contains { $0.level == .error }
        }
        if failed.isEmpty { return "Sync finished" }
        if failed.count == snapshots.count { return "Sync failed for every provider" }
        let names = ListFormatter.localizedString(byJoining: failed.map(\.displayName))
        return "Sync finished. \(names) could not sync"
    }
}

/// A second keyboard refresh joins the pending run synchronously: one run, one announcement.
@MainActor
public final class SyncAnnouncer {
    private var pending: Task<Void, Never>?

    public init() {}

    public func refreshAndAnnounce(
        refresh: @escaping @MainActor () async -> Void,
        text: @escaping @MainActor () -> String,
        post: @escaping @MainActor (String) -> Void
    ) -> Task<Void, Never> {
        if let pending { return pending }
        let task = Task { @MainActor in
            await refresh()
            post(text())
            pending = nil
        }
        pending = task
        return task
    }
}
