import XCTest
import os
@testable import AIUsageDashboardCore

/// Exercise real refresh/carry-forward and provider discovery, with no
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
        XCTAssertEqual(SavedAgeCopy.dataAt(lastSyncedAt: now, snapshots: live), now,
                       "the carried gauge names its age separately from fresh local counts")
        XCTAssertEqual(ConfidenceSource.quotaCaption(.estimated, provider: "Claude Code", observedAt: earlier,
                                                     now: now, refreshWindow: 300),
                       "Last reading from Claude Code, 10 min ago")
    }

    func testExpiredSignInAfterLiveQuotaKeepsHeaderFreshThroughNextDay() async throws {
        let start = Date(timeIntervalSince1970: 1_800_010_000)
        let dates = [0.0, 600, 7_200, 86_400].map { start.addingTimeInterval($0) }
        let clock = OSAllocatedUnfairLock(initialState: start)
        let providers = [ProviderID.claudeCode, .cursor, .codex].map { id in
            RefreshSequence(snapshots: dates.enumerated().map { index, date in
                let window = QuotaWindow(
                    providerID: id, type: .session, used: 40, limit: 100,
                    resetAt: start.addingTimeInterval(3_600), confidence: .providerReported,
                    source: "fixture", observedAt: start
                )
                let windows = id != .codex && index == 0 ? [window] : []
                return ProviderSnapshot(
                    providerID: id, displayName: id.rawValue, authStatus: .authenticated,
                    quotaWindows: windows,
                    todayUsage: TokenUsage(inputTokens: (index + 1) * 1_000_000, confidence: .exact),
                    weekUsage: .unavailable, lastSyncedAt: date,
                    accounts: [ProviderAccountUsage(id: id.rawValue, label: id.rawValue,
                        quotaWindows: windows, todayUsage: .unavailable,
                        quotaStatus: id == .codex || index == 0 ? .eligible : .expiredCredentials)]
                )
            })
        }
        let engine = SyncEngine(
            registry: ProviderRegistry(providers: providers), store: UsageStore(directory: root),
            quotaSeriesStore: QuotaSeriesStore(directory: root),
            agentSnapshotWriter: AgentSnapshotWriter(directory: root), watcher: FileWatcher(paths: []),
            evaluateThresholds: { _ in }, now: { clock.withLock { $0 } }
        )
        for (index, date) in dates.enumerated() {
            clock.withLock { $0 = date }
            let live = await engine.refreshFromUser()
            for id in [ProviderID.claudeCode, .cursor] {
                let snapshot = try XCTUnwrap(live.first { $0.providerID == id })
                XCTAssertEqual(snapshot.todayUsage.totalTokens, (index + 1) * 1_000_000)
                let carried = try XCTUnwrap(snapshot.accounts?.first?.quotaWindows.first)
                XCTAssertEqual(carried.observedAt, start)
                if index > 1 { XCTAssertNil(carried.used, "past-reset quota must have no number") }
            }
            let dataAt = SavedAgeCopy.dataAt(lastSyncedAt: date, snapshots: live)
            XCTAssertEqual(dataAt, date, "fresh counts at +\(Int(date.timeIntervalSince(start))) seconds")
            XCTAssertFalse(SavedAgeCopy.isStale(dataAt: dataAt, now: date, refreshWindow: 300))
        }
    }

    func testQuotaWithoutANumberOrPastResetCannotAgeFreshCounts() {
        let now = Date(timeIntervalSince1970: 1_800_010_000)
        for status in [AccountQuotaStatus.cooldown, .requestFailed, .eligible] {
            for missingNumber in [false, true] {
                let window = QuotaWindow(
                    providerID: .claudeCode, type: .session, used: missingNumber ? nil : 40, limit: 100,
                    resetAt: now.addingTimeInterval(missingNumber ? 3_600 : 0),
                    confidence: .providerReported, source: "fixture", observedAt: now.addingTimeInterval(-600)
                )
                let snapshot = ProviderSnapshot(
                    providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
                    quotaWindows: [window], todayUsage: TokenUsage(inputTokens: 1_000_000, confidence: .exact),
                    weekUsage: .unavailable, lastSyncedAt: now,
                    accounts: [ProviderAccountUsage(id: "claude", label: "Claude", quotaWindows: [window],
                                                    todayUsage: .unavailable, quotaStatus: status)]
                )
                XCTAssertEqual(SavedAgeCopy.dataAt(lastSyncedAt: now, snapshots: [snapshot]), now,
                               "\(status), missing number: \(missingNumber)")
            }
        }
    }

    func testRoutinePauseBesideHealthyCodexKeepsLivePresentation() async throws {
        let now = Date(timeIntervalSince1970: 1_800_010_000)
        let engine = engine([
            RefreshSequence(snapshots: [snapshot(.claudeCode, at: now),
                snapshot(.claudeCode, at: now, status: .cooldown)]),
            RefreshSequence(snapshots: [snapshot(.codex, at: now)])
        ], now: now)
        let model = model(engine, now: now)
        await model.refresh()
        // A second live sync pauses Claude; Codex and local counts keep refreshing.
        await model.refresh()
        XCTAssertFalse(model.showingSavedSnapshots, "a live pause must not select the Saved footer")
        XCTAssertNil(model.savedSnapshotsDate)
        let dataAt = SavedAgeCopy.dataAt(lastSyncedAt: model.lastSyncedAt, snapshots: model.snapshots)
        XCTAssertEqual(dataAt, now)
        XCTAssertFalse(SavedAgeCopy.isStale(dataAt: dataAt, showingSaved: model.showingSavedSnapshots,
                                           now: now, refreshWindow: 300), "live numbers stay undimmed")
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
        XCTAssertFalse(model.showingSavedSnapshots)
        XCTAssertNil(model.savedSnapshotsDate)
        XCTAssertEqual(SavedAgeCopy.dataAt(lastSyncedAt: model.lastSyncedAt, snapshots: model.visibleSnapshots), now)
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
        let ranked = ["Claude", "Codex", "Grok Build", "Gemini", "Grok"]
        let failing: Set<String> = ["Claude", "Gemini"]
        XCTAssertEqual(StatusRows.keepingFailures(ranked, limit: 3) { failing.contains($0) },
                       ["Codex", "Grok Build", "Grok", "Claude", "Gemini"])
    }

    /// The view is not part of Core; check its call-site contract as the existing saved-row
    /// test does, so the UI cannot drop a failure row or a settings-change refresh.
    func testThrownSyncWithoutSavedSnapshotKeepsFailureRow() async throws {
        let now = Date(timeIntervalSince1970: 1_800_010_000)
        let model = model(engine([ThrowingRefresh()], now: now), now: now)
        await model.refresh()
        let failed = try XCTUnwrap(model.snapshot(for: .cursor))
        XCTAssertTrue(model.todayIsUnknown)
        XCTAssertFalse(model.isAvailable(.cursor))
        XCTAssertEqual(ProviderStatusLine.line(for: failed, now: now),
                       ProviderStatusLine(text: "Couldn't reach Grok Build", action: .retry))
        let source = try uiSource("MenuBar/MenuBarView.swift")
        let start = try XCTUnwrap(source.range(of: "var rowSnapshots:")).upperBound
        let end = try XCTUnwrap(source.range(of: "/// Plan-value", range: start..<source.endIndex)).lowerBound
        XCTAssertTrue(source[start..<end].contains("|| statusLine"), "the failure row must explain the unknown hero")
    }

    func testAgentsQuotaToggleQueuesRefreshAfterSettingsChange() throws {
        let source = try uiSource("Connections/ConnectionRow.swift")
        let start = try XCTUnwrap(source.range(of: ".onChange(of: liveEnabled)")).upperBound
        XCTAssertTrue(source[start...].prefix(160).contains("refresh(afterSettingsChange: true)"))
    }

    private func uiSource(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("AIUsageDashboardApp/UI")
        if path == "MenuBar/MenuBarView.swift" {
            return try menuBarSource(at: app.appendingPathComponent(path))
        }
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}

extension LiveFailureRegressionTests {
    func testExpiredQuotaOnlySignInKeepsHealthyHeaderFreshAcrossDays() async throws {
        let start = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_010_000))
            .addingTimeInterval(9 * 3_600)
        let dates = [0.0, 600, 7_200, 86_400, 87_000].map { start.addingTimeInterval($0) }
        let clock = OSAllocatedUnfairLock(initialState: start)
        for id in [ProviderID.grok, .gemini, .cursor] {
            for expiredFromLaunch in [false, true] {
                let quotaOnly = RefreshSequence(snapshots: dates.enumerated().map { index, date in
                    let expired = expiredFromLaunch || index > 0
                    let windows = expired ? [] : [QuotaWindow(
                        providerID: id, type: .weekly, used: 40, limit: 100,
                        confidence: .providerReported, source: "fixture", observedAt: start
                    )]
                    return ProviderSnapshot(
                        providerID: id, displayName: id.rawValue,
                        authStatus: expired ? .unauthenticated : .authenticated,
                        quotaWindows: windows, todayUsage: .unavailable, weekUsage: .unavailable,
                        lastSyncedAt: date,
                        accounts: [ProviderAccountUsage(id: id.rawValue, label: "default", quotaWindows: windows,
                            todayUsage: .unavailable, quotaStatus: expired ? .expiredCredentials : .eligible)]
                    )
                })
                let healthy = RefreshSequence(snapshots: dates.map { snapshot(.codex, at: $0) })
                let engine = SyncEngine(
                    registry: ProviderRegistry(providers: [quotaOnly, healthy]), store: UsageStore(directory: root),
                    quotaSeriesStore: QuotaSeriesStore(directory: root),
                    agentSnapshotWriter: AgentSnapshotWriter(directory: root), watcher: FileWatcher(paths: []),
                    evaluateThresholds: { _ in }, now: { clock.withLock { $0 } }
                )
                for date in dates {
                    clock.withLock { $0 = date }
                    let live = await engine.refreshFromUser()
                    let reading = try XCTUnwrap(live.first { $0.providerID == id })
                    XCTAssertNil(reading.todayUsage.totalTokens)
                    XCTAssertEqual(reading.lastSyncedAt, date, "no daily count was carried for \(id)")
                    let dataAt = SavedAgeCopy.dataAt(lastSyncedAt: date, snapshots: live)
                    XCTAssertEqual(dataAt, date, "\(id), expired from launch: \(expiredFromLaunch), \(date)")
                    XCTAssertEqual(SavedAgeCopy.updatedLine(dataAt: dataAt, now: date), "Updated just now")
                    XCTAssertFalse(SavedAgeCopy.isStale(dataAt: dataAt, now: date, refreshWindow: 300))
                }
            }
        }
    }

    func testExpiredCursorOnlineCountKeepsItsAgeUntilMidnight() async throws {
        let start = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_010_000))
            .addingTimeInterval(9 * 3_600)
        let dates = [0.0, 600, 7_200, 86_400].map { start.addingTimeInterval($0) }
        let clock = OSAllocatedUnfairLock(initialState: start)
        let cursor = RefreshSequence(snapshots: dates.enumerated().map { index, date in
            ProviderSnapshot(
                providerID: .cursor, displayName: "Grok Build",
                authStatus: index == 0 ? .authenticated : .unauthenticated,
                todayUsage: index == 0 ? TokenUsage(inputTokens: 500_000, confidence: .exact) : .unavailable,
                weekUsage: .unavailable, lastSyncedAt: date,
                accounts: [ProviderAccountUsage(id: "cursor", label: "Grok Build", quotaWindows: [],
                    todayUsage: .unavailable, quotaStatus: index == 0 ? .eligible : .expiredCredentials)]
            )
        })
        let healthy = RefreshSequence(snapshots: dates.map { snapshot(.codex, at: $0) })
        let engine = SyncEngine(
            registry: ProviderRegistry(providers: [cursor, healthy]), store: UsageStore(directory: root),
            quotaSeriesStore: QuotaSeriesStore(directory: root),
            agentSnapshotWriter: AgentSnapshotWriter(directory: root), watcher: FileWatcher(paths: []),
            evaluateThresholds: { _ in }, now: { clock.withLock { $0 } }
        )
        for (index, date) in dates.enumerated() {
            clock.withLock { $0 = date }
            let live = await engine.refreshFromUser()
            let carried = try XCTUnwrap(live.first { $0.providerID == .cursor })
            let dataAt = SavedAgeCopy.dataAt(lastSyncedAt: date, snapshots: live)
            if index < 3 {
                XCTAssertEqual(carried.todayUsage.totalTokens, 500_000)
                XCTAssertEqual(carried.lastSyncedAt, start, "the carried count keeps its original reading time")
                XCTAssertEqual(dataAt, start)
                XCTAssertEqual(SavedAgeCopy.isStale(dataAt: dataAt, now: date, refreshWindow: 300), index > 0)
                if index > 0 {
                    XCTAssertEqual(SavedAgeCopy.updatedLine(dataAt: dataAt, now: date),
                                   index == 1 ? "Updated 10 min ago" : "Updated 2 h ago")
                }
            } else {
                XCTAssertNil(carried.todayUsage.totalTokens, "yesterday's count must not be replayed today")
                XCTAssertEqual(dataAt, date, "with no carried count, the header follows today's healthy reading")
                XCTAssertFalse(SavedAgeCopy.isStale(dataAt: dataAt, now: date, refreshWindow: 300))
            }
        }
    }
}

private struct ThrowingRefresh: UsageProvider {
    let id: ProviderID = .cursor
    let displayName = "Grok Build"
    let capabilities: ProviderCapabilities = [.quota]

    func detectAvailability() async -> ProviderAvailability { .installed }
    func authenticate() async throws -> AuthStatus { .authenticated }
    func fetchSnapshot() async throws -> ProviderSnapshot { throw URLError(.notConnectedToInternet) }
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
