import XCTest
@testable import AIUsageDashboardCore

/// What VoiceOver hears when ⌘R finishes (#97): a provider that failed is named, never
/// passed off as synced.
final class SyncAnnouncementTests: XCTestCase {
    private func snapshot(
        _ name: String, auth: AuthStatus = .authenticated, warning: ProviderWarning.Level? = nil
    ) -> ProviderSnapshot {
        ProviderSnapshot(
            providerID: .cursor, displayName: name, authStatus: auth,
            todayUsage: .unavailable, weekUsage: .unavailable,
            warnings: warning.map { [ProviderWarning(message: "x", level: $0)] } ?? []
        )
    }

    func testCleanSyncSaysFinished() {
        let text = SyncAnnouncement.text(
            errorMessage: nil, snapshots: [snapshot("Cursor"), snapshot("Codex", warning: .info)]
        )
        XCTAssertEqual(text, "Sync finished")
    }

    func testFailedProvidersAreNamed() {
        let snapshots = [snapshot("Cursor", auth: .error), snapshot("Codex"), snapshot("Gemini", warning: .error)]
        XCTAssertEqual(
            SyncAnnouncement.text(errorMessage: nil, snapshots: snapshots),
            "Sync finished. Cursor and Gemini could not sync"
        )
    }

    func testEveryProviderFailingOrAnErrorSaysFailed() {
        XCTAssertEqual(
            SyncAnnouncement.text(errorMessage: nil, snapshots: [snapshot("Cursor", auth: .error)]),
            "Sync failed for every provider"
        )
        XCTAssertEqual(SyncAnnouncement.text(errorMessage: "offline", snapshots: []), "Sync failed")
    }
}
