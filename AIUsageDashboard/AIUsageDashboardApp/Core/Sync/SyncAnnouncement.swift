import Foundation

/// What VoiceOver says when a keyboard sync (⌘R) ends (#97). A refresh has no visible end
/// for a VoiceOver user, and a provider that failed must not be passed off as synced.
public enum SyncAnnouncement {
    /// A provider failed when its sign-in errored or it reported an error-level warning.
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
