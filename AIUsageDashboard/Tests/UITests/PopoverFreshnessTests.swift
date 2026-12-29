import XCTest
@testable import AIUsageDashboardCore

final class PopoverFreshnessTests: XCTestCase {
    @MainActor
    func testToggleFreshnessRemainsVisibleAfterCompletionExpires() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        let model = DashboardViewModel()
        model.lastSyncedAt = now
        for age in [1.0, 20, 120] {
            let freshness = PopoverFreshness(viewModel: model,
                now: now.addingTimeInterval(age), lowPower: false,
                refreshingAfterUpdate: false, completedAt: now)
            XCTAssertEqual(freshness.rowLabel, age < 60 ? "just now" : "2m ago")
            XCTAssertFalse(freshness.isStale)
        }
    }

    @MainActor
    func testFailedFirstSyncWithoutEarlierReadingDoesNotClaimJustUpdated() async throws {
        let model = try await failedSyncModel(savedAt: nil)
        let freshness = PopoverFreshness(viewModel: model, now: Date(), lowPower: false,
            refreshingAfterUpdate: false, completedAt: Date())
        XCTAssertEqual(model.snapshots.count, 2)
        XCTAssertEqual(model.snapshot(for: .cursor)?.authStatus, .error)
        XCTAssertNil(model.snapshot(for: .cursor)?.lastSyncedAt)
        XCTAssertTrue(model.showingSavedSnapshots)
        XCTAssertNil(model.savedSnapshotsDate)
        XCTAssertEqual(freshness.line, "Not updated yet")
        XCTAssertTrue(freshness.isStale)
        XCTAssertEqual(SavedAgeCopy.statusLine(savedAt: model.savedSnapshotsDate, updating: false, now: Date()),
            "Saved earlier")
    }

    @MainActor
    func testFailedSyncWithEarlierReadingKeepsItsAge() async throws {
        let now = Date()
        let earlier = now.addingTimeInterval(-720)
        let model = try await failedSyncModel(savedAt: earlier)
        let freshness = PopoverFreshness(viewModel: model, now: now, lowPower: false,
            refreshingAfterUpdate: false, completedAt: now)
        XCTAssertTrue(model.showingSavedSnapshots)
        XCTAssertEqual(model.savedSnapshotsDate, earlier)
        XCTAssertEqual(model.snapshot(for: .cursor)?.lastSyncedAt, earlier)
        XCTAssertEqual(freshness.line, "Updated 12 min ago")
        XCTAssertTrue(freshness.isStale)
    }

    /// Real registry → sync engine → view model, with a fresh store unless explicitly seeded.
    @MainActor
    private func failedSyncModel(savedAt: Date?) async throws -> DashboardViewModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "tokei.first-sync." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        for id in [ProviderID.codex, .cursor] {
            defaults.set(false, forKey: ProviderVisibility.key(for: id))
        }
        let store = UsageStore(directory: root)
        if let savedAt {
            await store.save(snapshot: ProviderSnapshot(providerID: .cursor, displayName: "Grok Build",
                authStatus: .authenticated, todayUsage: .unavailable, weekUsage: .unavailable,
                lastSyncedAt: savedAt))
        }
        let series = QuotaSeriesStore(directory: root)
        let engine = SyncEngine(
            registry: ProviderRegistry(providers: [FirstSyncProvider(id: .codex), FirstSyncProvider(id: .cursor)]),
            store: store, quotaSeriesStore: series, agentSnapshotWriter: AgentSnapshotWriter(directory: root),
            watcher: FileWatcher(paths: []), evaluateThresholds: { _ in })
        let model = DashboardViewModel(syncEngine: engine, store: store,
            burnStateStore: BurnStateStore(directory: root), quotaSeriesStore: series,
            burnDefaults: defaults, notifyBurn: { _, _, _ in })
        await model.refresh()
        return model
    }

    @MainActor
    func testPeriodicRefreshHandoffDoesNotFlashStaleButMissedRefreshDoes() {
        let reading = Date(timeIntervalSince1970: 1_793_178_000)
        let model = DashboardViewModel()
        model.lastSyncedAt = reading
        func present(_ seconds: TimeInterval) -> PopoverFreshness {
            PopoverFreshness(viewModel: model, now: reading.addingTimeInterval(seconds), lowPower: false,
                refreshingAfterUpdate: false, completedAt: nil)
        }
        for seconds in [299.0, 300, 300.1, 305, 315] {
            XCTAssertFalse(present(seconds).isStale, "Periodic handoff at \(seconds)s")
            XCTAssertNil(present(seconds).line, "Periodic handoff must not insert an age row")
        }
        XCTAssertTrue(present(315.1).isStale, "Tolerance must not hide a missed refresh")
        XCTAssertEqual(present(315.1).line, "Updated 5 min ago")
        model.lastSyncedAt = reading.addingTimeInterval(310)
        XCTAssertFalse(present(315.1).isStale)
        XCTAssertNil(present(315.1).line, "A silent replacement does not announce completion")
    }

    @MainActor
    func testLowPowerModeAgeAndDimmingUseTheSameWindow() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        let model = DashboardViewModel()
        func present(age: TimeInterval, lowPower: Bool) -> PopoverFreshness {
            model.lastSyncedAt = now.addingTimeInterval(-age)
            return PopoverFreshness(viewModel: model, now: now, lowPower: lowPower,
                refreshingAfterUpdate: false, completedAt: nil)
        }
        for age in [301.0, 720, 1800, 1815] {
            XCTAssertFalse(present(age: age, lowPower: true).isStale)
            XCTAssertNil(present(age: age, lowPower: true).line,
                "Low Power Mode must not show stale age beside a fresh hero")
        }
        XCTAssertTrue(present(age: 1815.1, lowPower: true).isStale)
        XCTAssertEqual(present(age: 1815.1, lowPower: true).line, "Updated 30 min ago")
        XCTAssertTrue(present(age: 720, lowPower: false).isStale)
        XCTAssertEqual(present(age: 720, lowPower: false).line, "Updated 12 min ago")
    }

    @MainActor
    func testPopoverPresentationReadsLiveModelAcrossSilentAndVisibleRefreshes() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        let model = DashboardViewModel()
        func present(upgrade: Bool = false, completedAt: Date? = nil) -> PopoverFreshness {
            PopoverFreshness(viewModel: model, now: now, lowPower: false,
                refreshingAfterUpdate: upgrade, completedAt: completedAt)
        }
        XCTAssertTrue(present().isStale)
        XCTAssertEqual(present().line, "Not updated yet")
        model.lastSyncedAt = now.addingTimeInterval(-720)
        XCTAssertTrue(present().isStale)
        XCTAssertEqual(present().line, "Updated 12 min ago")
        // Same presented model; a background update has no visible progress/completion.
        model.lastSyncedAt = now
        XCTAssertFalse(present().isStale)
        XCTAssertNil(present().line)
        model.isLoading = true
        XCTAssertEqual(present().line, "Updating…")
        XCTAssertEqual(present(upgrade: true).line, "Refreshing after update…")
        model.isLoading = false
        XCTAssertEqual(present(completedAt: now).line, "Updated just now")
        XCTAssertNil(present().line, "Reopening cannot reuse another presentation's completion")
    }

    @MainActor
    func testPresentationUsesLiveVisibleProviderReadingsInsteadOfGlobalSyncTime() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        let defaults = UserDefaults.standard
        let before = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        var arguments = before
        arguments[ProviderVisibility.key(for: .codex)] = false
        arguments[ProviderVisibility.key(for: .claudeCode)] = true
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let model = DashboardViewModel()
        model.lastSyncedAt = now
        func reading(_ id: ProviderID, age: TimeInterval) -> ProviderSnapshot {
            ProviderSnapshot(providerID: id, displayName: id.rawValue, authStatus: .authenticated,
                todayUsage: .unavailable, weekUsage: .unavailable, lastSyncedAt: now.addingTimeInterval(-age))
        }
        func present() -> PopoverFreshness {
            PopoverFreshness(viewModel: model, now: now, lowPower: false,
                refreshingAfterUpdate: false, completedAt: nil)
        }
        model.snapshots = [reading(.codex, age: 720), reading(.claudeCode, age: 3600)]
        XCTAssertTrue(present().isStale)
        XCTAssertEqual(present().line, "Updated 12 min ago", "A hidden provider must not age the hero")
        // Only the provider's reading changes; the global completion time stays the same.
        model.snapshots = [reading(.codex, age: 0), reading(.claudeCode, age: 3600)]
        XCTAssertFalse(present().isStale)
        XCTAssertNil(present().line)
    }
}

private struct FirstSyncProvider: UsageProvider {
    let id: ProviderID
    var displayName: String { id.rawValue }
    var capabilities: ProviderCapabilities { [.localLog, .tokenUsage] }
    func detectAvailability() async -> ProviderAvailability { .installed }
    func authenticate() async throws -> AuthStatus { .authenticated }
    func fetchSnapshot() async throws -> ProviderSnapshot {
        if id == .cursor { throw URLError(.notConnectedToInternet) }
        return ProviderSnapshot(providerID: id, displayName: displayName, authStatus: .authenticated,
            todayUsage: .unavailable, weekUsage: .unavailable, lastSyncedAt: Date())
    }
}

extension PopoverFreshnessTests {
    @MainActor
    func testGrokBuildRenamePreservesLegacySettingsAndHistory() async throws {
        let suite = "GrokBuildMigration-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "provider_hidden_cursor")
        defaults.set(true, forKey: "cursorNetworkUsageEnabled")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Literal legacy disk schema: changing the enum raw value must break this test.
        let history = """
        {"snapshots":[],"dailyUsages":[{"providerID":"cursor","day":0},
        {"providerID":"cursor","date":0,"tokenUsage":{"inputTokens":123,"confidence":"localParsed"}}]}
        """
        try Data(history.utf8).write(to: directory.appendingPathComponent("usage-store.json"))
        let provider = CursorProvider(userDefaults: defaults)
        let name = await provider.displayName
        let id = await provider.id
        XCTAssertEqual(name, "Grok Build")
        XCTAssertEqual(id.rawValue, "cursor")
        XCTAssertTrue(ProviderVisibility.isHidden(id, defaults: defaults))
        XCTAssertTrue(provider.capabilities.contains(.providerEndpoint))
        let store = UsageStore(directory: directory)
        let saved = await store.dailyHistory(providerID: id)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.tokenUsage.inputTokens, 123)
    }
}
