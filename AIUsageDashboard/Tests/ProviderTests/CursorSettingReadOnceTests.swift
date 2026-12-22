import XCTest
@testable import AIUsageDashboardCore

extension CursorProviderTests {
    func testRefreshReadsLiveUsageSettingOnceWithoutFalseSignInWarning() async throws {
        let stateDB = tempDirectory.appendingPathComponent("state.vscdb")
        try createStateDatabase(at: stateDB, rows: offlineRows(tabAccepted: 0, composerAccepted: 0))
        let defaults = try XCTUnwrap(FlippingCursorUserDefaults(suiteName: UUID().uuidString))
        // The reader checks object presence before calling bool(forKey:).
        defaults.set(false, forKey: "cursorNetworkUsageEnabled")
        defer { defaults.removeObject(forKey: "cursorNetworkUsageEnabled") }
        userDefaults = defaults

        let snapshot = try await makeProvider(stateDB: stateDB).fetchSnapshot()

        XCTAssertFalse(snapshot.warnings.contains { $0.message.contains("Open Grok Build and sign in") })
        XCTAssertEqual(defaults.liveUsageReadCount, 1)
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .disabled)
        XCTAssertNil(snapshot.todayUsage.totalTokens)
    }

    func testNextRefreshHonorsLiveUsageEnabledAfterTokenFreeParse() async throws {
        let stateDB = tempDirectory.appendingPathComponent("state.vscdb")
        try createStateDatabase(at: stateDB, rows: offlineRows(tabAccepted: 0, composerAccepted: 0))
        let client = MockCursorUsageClient(
            csv: .success(CursorFixtures.usageEventsCSV),
            summary: .success(Data(CursorFixtures.usageSummary.utf8))
        )
        let fileManager = CountingFileManager()
        let provider = makeProvider(stateDB: stateDB, client: client, fileManager: fileManager)
        userDefaults.set(false, forKey: "cursorNetworkUsageEnabled")

        let offline = try await provider.fetchSnapshot()
        XCTAssertNil(offline.todayUsage.totalTokens)
        XCTAssertEqual(offline.accounts?.first?.quotaStatus, .disabled)
        XCTAssertEqual(fileManager.cursorSnapshotDirectories.count, 1)

        userDefaults.set(true, forKey: "cursorNetworkUsageEnabled")
        let online = try await provider.fetchSnapshot()

        XCTAssertEqual(online.todayUsage.totalTokens, 1500)
        XCTAssertEqual(online.accounts?.first?.quotaStatus, .eligible)
        XCTAssertFalse(online.warnings.contains { $0.message.contains("Open Grok Build and sign in") })
        XCTAssertEqual(fileManager.cursorSnapshotDirectories.count, 2,
                       "Enabling live usage must not reuse the cached token-free parse")
    }
}

private final class FlippingCursorUserDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var readCount = 0

    var liveUsageReadCount: Int { lock.withLock { readCount } }

    override func bool(forKey defaultName: String) -> Bool {
        guard defaultName == "cursorNetworkUsageEnabled" else { return super.bool(forKey: defaultName) }
        return lock.withLock {
            readCount += 1
            return readCount > 1
        }
    }
}
