import XCTest
@testable import AIUsageDashboardCore

/// Fix round 1: exercise real refresh/carry-forward and provider discovery, with no
/// credentials, network, shared stores or mutable wall-clock fixture.
@MainActor
final class LiveFailureRegressionTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = "LiveFailureRegressionTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func snapshot(
        _ id: ProviderID, at syncedAt: Date, tokens: Int = 1_000_000,
        status: AccountQuotaStatus = .eligible
    ) -> ProviderSnapshot {
        ProviderSnapshot(
            providerID: id, displayName: id.rawValue, authStatus: .authenticated,
            todayUsage: TokenUsage(inputTokens: tokens, confidence: .exact),
            weekUsage: .unavailable, lastSyncedAt: syncedAt,
            accounts: [ProviderAccountUsage(id: id.rawValue, label: id.rawValue,
                quotaWindows: [], todayUsage: .unavailable, quotaStatus: status)]
        )
    }

    private func engine(_ providers: [any UsageProvider], now: Date) -> SyncEngine {
        SyncEngine(
            registry: ProviderRegistry(providers: providers), store: UsageStore(directory: root),
            quotaSeriesStore: QuotaSeriesStore(directory: root),
            agentSnapshotWriter: AgentSnapshotWriter(directory: root), watcher: FileWatcher(paths: []),
            evaluateThresholds: { _ in }, now: { now }
        )
    }

    private func model(_ engine: SyncEngine, now: Date) -> DashboardViewModel {
        DashboardViewModel(
            syncEngine: engine, store: UsageStore(directory: root), now: { now },
            burnStateStore: BurnStateStore(directory: root), quotaSeriesStore: QuotaSeriesStore(directory: root),
            burnDefaults: defaults, burnPricing: { PricingEngine(table: PricingTable(rates: [:])) },
            notifyBurn: { _, _ in }
        )
    }

    func testExpiredClaudeSignInKeepsLiveCountsAndFreshAgeAcrossThreeSyncs() async throws {
        let start = Date(timeIntervalSince1970: 1_800_010_000)
        let dates = (0..<3).map { start.addingTimeInterval(Double($0) * 600) }
        let provider = RefreshSequence(snapshots: dates.enumerated().map {
            snapshot(.claudeCode, at: $0.element, tokens: ($0.offset + 1) * 1_000_000,
                     status: .expiredCredentials)
        })
        let engine = engine([provider], now: dates[2])
        for (index, date) in dates.enumerated() {
            let live = await engine.refreshFromUser()
            XCTAssertEqual(live.first?.todayUsage.totalTokens, (index + 1) * 1_000_000)
            XCTAssertEqual(live.first?.lastSyncedAt, date, "fresh local counts keep this sync's time")
            let dataAt = SavedAgeCopy.dataAt(lastSyncedAt: date, snapshots: live)
            XCTAssertEqual(dataAt, date)
            XCTAssertFalse(SavedAgeCopy.isStale(dataAt: dataAt, now: date, refreshWindow: 300))
        }
    }

    func testUninstalledGeminiDoesNotFreezeHeaderAcrossThreeSyncs() async throws {
        let now = Date()
        let old = snapshot(.gemini, at: now.addingTimeInterval(-1_200), tokens: 0,
                           status: .expiredCredentials)
        await UsageStore(directory: root).save(snapshots: [old])
        let gemini = GeminiProvider(credentialsFileURL: root.appendingPathComponent("missing/oauth_creds.json"))
        let healthy = RefreshSequence(snapshots: [snapshot(.codex, at: now)])
        let engine = engine([gemini, healthy], now: now)
        for _ in 0..<3 {
            let live = await engine.refreshFromUser()
            let dataAt = SavedAgeCopy.dataAt(lastSyncedAt: now, snapshots: live)
            XCTAssertEqual(dataAt, now, "an uninstalled CLI cannot age a healthy provider")
            XCTAssertFalse(SavedAgeCopy.isStale(dataAt: dataAt, now: now, refreshWindow: 300))
        }
    }

    func testExpiredQuotaKeepsItsObservationAgeBesideFreshLocalCounts() async throws {
        let now = Date(timeIntervalSince1970: 1_800_010_000)
        let earlier = now.addingTimeInterval(-600)
        let window = QuotaWindow(providerID: .claudeCode, type: .session, used: 40, limit: 100,
                                 confidence: .providerReported, source: "fixture", observedAt: earlier)
        let good = ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
            quotaWindows: [window], todayUsage: TokenUsage(inputTokens: 1_000_000, confidence: .exact),
            weekUsage: .unavailable, lastSyncedAt: earlier,
            accounts: [ProviderAccountUsage(id: ProviderID.claudeCode.rawValue, label: "Claude",
                quotaWindows: [window], todayUsage: .unavailable, quotaStatus: .eligible)]
        )
        let provider = RefreshSequence(snapshots: [good,
            snapshot(.claudeCode, at: now, tokens: 2_000_000, status: .expiredCredentials)])
        let engine = engine([provider], now: now)
        _ = await engine.refreshFromUser()
        let live = await engine.refreshFromUser()
        XCTAssertEqual(live.first?.lastSyncedAt, now)
        XCTAssertEqual(live.first?.todayUsage.totalTokens, 2_000_000)
        XCTAssertEqual(live.first?.accounts?.first?.quotaWindows.first?.observedAt, earlier)
        XCTAssertEqual(SavedAgeCopy.dataAt(lastSyncedAt: now, snapshots: live), earlier,
                       "carried quota keeps its own age even though local counts just refreshed")
    }

    func testHiddenProviderCannotSetLiveHeaderAge() async {
        let now = Date(timeIntervalSince1970: 1_800_010_000)
        defaults.set(true, forKey: "provider_hidden_gemini")
        let engine = engine([
            RefreshSequence(snapshots: [snapshot(.claudeCode, at: now, status: .cooldown)]),
            RefreshSequence(snapshots: [snapshot(.gemini, at: now.addingTimeInterval(-7_200))])
        ], now: now)
        let model = model(engine, now: now)
        await model.refresh()
        XCTAssertTrue(model.showingSavedSnapshots)
        XCTAssertEqual(model.savedSnapshotsDate, now)
    }

    func testHiddenProviderCannotSetSavedLaunchHeaderAge() async {
        let now = Date(timeIntervalSince1970: 1_800_010_000)
        let visibleAt = now.addingTimeInterval(-600)
        defaults.set(true, forKey: "provider_hidden_gemini")
        await UsageStore(directory: root).save(snapshots: [
            snapshot(.codex, at: visibleAt), snapshot(.gemini, at: now)
        ])
        let model = model(engine([], now: now), now: now)
        await model.loadSavedSnapshots()
        XCTAssertEqual(model.savedSnapshotsDate, visibleAt)
    }

    func testUninstalledProvidersHaveNoSignInRowAndKeepHealthyRanking() async throws {
        let now = Date()
        let missing = root.appendingPathComponent("missing")
        let gemini = try await GeminiProvider(credentialsFileURL: missing.appendingPathComponent("oauth_creds.json"))
            .fetchSnapshot()
        let grok = try await GrokProvider(grokHome: missing).fetchSnapshot()
        XCTAssertNil(ProviderStatusLine.line(for: gemini))
        XCTAssertNil(ProviderStatusLine.line(for: grok))
        let ranked = [snapshot(.claudeCode, at: now), snapshot(.codex, at: now),
                      snapshot(.cursor, at: now), gemini, grok]
        let rows = StatusRows.keepingFailures(ranked, limit: 3) { ProviderStatusLine.line(for: $0) != nil }
        XCTAssertEqual(rows.map(\.providerID), [.claudeCode, .codex, .cursor])
        XCTAssertTrue(QuotaGap.lensIsEmpty([gemini, grok].map {
            (gap: QuotaGap.noSource, hasStatus: ProviderStatusLine.line(for: $0) != nil)
        }), "no installed providers keeps the Add a provider empty state")
    }

    func testFailuresAreAddedAfterThreeHealthyRows() {
        let ranked = ["Claude", "Codex", "Cursor", "Gemini", "Grok"]
        let failing: Set<String> = ["Claude", "Gemini"]
        XCTAssertEqual(StatusRows.keepingFailures(ranked, limit: 3) { failing.contains($0) },
                       ["Codex", "Cursor", "Grok", "Claude", "Gemini"])
    }

    /// The view is not part of Core; check its call-site contract as the existing saved-row
    /// test does, so the UI cannot bypass availability or drop a settings-change refresh.
    func testPopoverRowsRequireAvailability() throws {
        let source = try uiSource("MenuBar/MenuBarView.swift")
        let start = try XCTUnwrap(source.range(of: "private var rowSnapshots:")).upperBound
        let end = try XCTUnwrap(source.range(of: "/// Plan-value", range: start..<source.endIndex)).lowerBound
        XCTAssertFalse(source[start..<end].contains("|| statusLine"), "unavailable failure rows must be excluded")
    }

    func testAgentsQuotaToggleQueuesRefreshAfterSettingsChange() throws {
        let source = try uiSource("Connections/ConnectionRow.swift")
        let start = try XCTUnwrap(source.range(of: ".onChange(of: liveEnabled)")).upperBound
        XCTAssertTrue(source[start...].prefix(160).contains("refresh(afterSettingsChange: true)"))
    }

    private func uiSource(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("AIUsageDashboardApp/UI")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}

private actor RefreshSequence: UsageProvider {
    nonisolated let id: ProviderID
    nonisolated let displayName = "Fixture"
    nonisolated let capabilities: ProviderCapabilities = [.quota]
    private var snapshots: [ProviderSnapshot]

    init(snapshots: [ProviderSnapshot]) {
        self.snapshots = snapshots
        self.id = snapshots[0].providerID
    }

    func detectAvailability() async -> ProviderAvailability { .installed }
    func authenticate() async throws -> AuthStatus { .authenticated }
    func fetchSnapshot() async throws -> ProviderSnapshot {
        let next = snapshots[0]
        if snapshots.count > 1 { snapshots.removeFirst() }
        return next
    }
}
