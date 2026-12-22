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
            errorMessage: nil, snapshots: [snapshot("Grok Build"), snapshot("Codex", warning: .info)]
        )
        XCTAssertEqual(text, "Sync finished")
    }

    func testFailedProvidersAreNamed() {
        let snapshots = [snapshot("Grok Build", auth: .error), snapshot("Codex"), snapshot("Gemini", warning: .error)]
        XCTAssertEqual(
            SyncAnnouncement.text(errorMessage: nil, snapshots: snapshots),
            "Sync finished. Grok Build and Gemini could not sync"
        )
    }

    func testEveryProviderFailingOrAnErrorSaysFailed() {
        XCTAssertEqual(
            SyncAnnouncement.text(errorMessage: nil, snapshots: [snapshot("Grok Build", auth: .error)]),
            "Sync failed for every provider"
        )
        XCTAssertEqual(SyncAnnouncement.text(errorMessage: "offline", snapshots: []), "Sync failed")
    }
}

/// Overlap is controlled by an explicit start signal and a closed stream, with no scheduler race.
@MainActor
final class SyncAnnouncerTests: XCTestCase {
    func testPressesDuringOneRefreshAnnounceOnce() async {
        let announcer = SyncAnnouncer()
        let started = expectation(description: "refresh entered")
        var refreshes = 0
        var posted: [String] = []
        let gate = AsyncStream<Void>.makeStream()
        let refresh: @MainActor () async -> Void = {
            refreshes += 1
            if refreshes == 1 { started.fulfill() }
            for await _ in gate.stream { }
        }
        let first = announcer.refreshAndAnnounce(
            refresh: refresh, text: { "Sync finished" }, post: { posted.append($0) }
        )
        await fulfillment(of: [started], timeout: 2)
        let second = announcer.refreshAndAnnounce(
            refresh: refresh, text: { "Sync finished" }, post: { posted.append($0) }
        )
        // Finish releases every reader, even if a regression incorrectly starts a second refresh.
        gate.continuation.finish()
        await first.value
        await second.value
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(posted, ["Sync finished"])
    }

    func testALaterPressAnnouncesItsOwnRefresh() async {
        let announcer = SyncAnnouncer()
        var posted: [String] = []
        await announcer.refreshAndAnnounce(
            refresh: {}, text: { "Sync finished" }, post: { posted.append($0) }
        ).value
        await announcer.refreshAndAnnounce(
            refresh: {}, text: { "Sync failed" }, post: { posted.append($0) }
        ).value
        XCTAssertEqual(posted, ["Sync finished", "Sync failed"])
    }
}
