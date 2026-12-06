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

/// ⌘R pressed again while a sync runs joins it: one refresh, one announcement (#97).
@MainActor
final class SyncAnnouncerTests: XCTestCase {
    func testPressesDuringOneRefreshAnnounceOnce() async {
        let announcer = SyncAnnouncer()
        var refreshes = 0
        var posted: [String] = []
        let gate = AsyncStream<Void>.makeStream()
        let refresh: @MainActor () async -> Void = {
            refreshes += 1
            for await _ in gate.stream { break }
        }
        let press = {
            Task {
                await announcer.refreshAndAnnounce(
                    refresh: refresh, text: { "Sync finished" }, post: { posted.append($0) }
                )
            }
        }
        let first = press()
        await Task.yield()
        let second = press()
        await Task.yield()
        gate.continuation.yield()
        await first.value
        await second.value
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(posted, ["Sync finished"])
    }

    func testALaterPressAnnouncesItsOwnRefresh() async {
        let announcer = SyncAnnouncer()
        var posted: [String] = []
        await announcer.refreshAndAnnounce(refresh: {}, text: { "Sync finished" }, post: { posted.append($0) })
        await announcer.refreshAndAnnounce(refresh: {}, text: { "Sync failed" }, post: { posted.append($0) })
        XCTAssertEqual(posted, ["Sync finished", "Sync failed"])
    }
}
