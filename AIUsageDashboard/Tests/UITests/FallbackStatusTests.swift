import XCTest
@testable import AIUsageDashboardCore

/// Issue #96 round 3: a sync that falls back to cached numbers says so (status and age), a
/// provider with no quota source anywhere empties the Quota lens, and a settings change
/// made during a sync is not dropped.
final class FallbackStatusTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func window(observedAt: Date?, confidence: MetricConfidence = .estimated) -> QuotaWindow {
        QuotaWindow(providerID: .claudeCode, type: .weekly, used: 40, limit: 100, remaining: 60,
                    resetAt: Self.now.addingTimeInterval(86_400), confidence: confidence,
                    source: "fixture", observedAt: observedAt)
    }

    private func claude(status: AccountQuotaStatus, windows: [QuotaWindow], retryAt: Date? = nil) -> ProviderSnapshot {
        ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
            quotaWindows: windows,
            todayUsage: TokenUsage(inputTokens: 1_200_000, outputTokens: 300_000, confidence: .exact),
            weekUsage: .unavailable,
            accounts: [ProviderAccountUsage(id: "a", label: "Claude", quotaWindows: windows,
                                            todayUsage: .unavailable, quotaStatus: status, quotaRetryAt: retryAt)]
        )
    }

    // MARK: Provider status from a cached fallback

    func testAPausedFallbackIsACooldownWithTheProvidersDeadline() {
        let until = Self.now.addingTimeInterval(120)
        let (status, retryAt) = ClaudeCodeProvider.status(for: .cooldown(until: until))
        XCTAssertEqual(status, .cooldown)
        XCTAssertEqual(retryAt, until)
        XCTAssertEqual(ClaudeCodeProvider.status(for: .requestFailed).0, .requestFailed)
        XCTAssertEqual(ClaudeCodeProvider.status(for: nil).0, .eligible)
    }

    func testProviderKeepsThePauseWhenTheClientServesCachedWindows() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "tokei.fallback." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "claudeNetworkUsageEnabled")
        let until = Self.now.addingTimeInterval(600)
        let cached = window(observedAt: Self.now.addingTimeInterval(-1800))
        let reading = ClaudeQuotaReading(windows: [cached], fallback: .cooldown(until: until))
        let client = CachedClaudeQuota(reading: reading)
        let provider = ClaudeCodeProvider(
            accounts: [ClaudeAccount(configDirectory: root.appendingPathComponent(".claude"), home: root)],
            usageClientFactory: { _ in client }, userDefaults: defaults
        )
        let snapshot = try await provider.fetchSnapshot()
        let account = try XCTUnwrap(snapshot.accounts?.first)
        XCTAssertEqual(account.quotaStatus, .cooldown, "cached windows during a 429 are not eligible")
        XCTAssertEqual(account.quotaRetryAt, until)
        XCTAssertEqual(account.quotaWindows.count, 1, "the cached reading stays on screen")
        XCTAssertEqual(ProviderStatusLine.line(for: snapshot, now: Self.now)?.text.hasPrefix("Paused until"), true)
    }

    // MARK: Data age

    func testCachedReadingMakesTheDataOlderThanTheSync() {
        let observed = Self.now.addingTimeInterval(-1800)
        let snapshot = claude(status: .requestFailed, windows: [window(observedAt: observed)])
        let dataAt = SavedAgeCopy.dataAt(lastSyncedAt: Self.now, snapshots: [snapshot])
        XCTAssertEqual(dataAt, observed)
        XCTAssertTrue(SavedAgeCopy.isStale(dataAt: dataAt, now: Self.now, refreshWindow: 300))
        XCTAssertEqual(SavedAgeCopy.updatedLine(dataAt: dataAt, now: Self.now), "Updated 30 min ago")
    }

    func testAClaudeCacheHitKeepsItsOwnAge() {
        let observed = Self.now.addingTimeInterval(-420)
        let snapshot = claude(status: .eligible, windows: [window(observedAt: observed, confidence: .providerReported)])
        let dataAt = SavedAgeCopy.dataAt(lastSyncedAt: Self.now, snapshots: [snapshot])
        XCTAssertEqual(dataAt, observed, "a 7-minute-old cached reading does not take the sync's time")
        XCTAssertTrue(SavedAgeCopy.isStale(dataAt: dataAt, now: Self.now, refreshWindow: 300))
    }

    // MARK: Status lines and captions

    func testASingleAccountProviderWhoseSyncThrewCannotBeReached() {
        let snapshot = ProviderSnapshot(providerID: .cursor, displayName: "Cursor", authStatus: .error,
                                        todayUsage: .unavailable, weekUsage: .unavailable)
        XCTAssertEqual(ProviderStatusLine.line(for: snapshot),
                       ProviderStatusLine(text: "Couldn't reach Cursor", action: .retry))
        let fine = ProviderSnapshot(providerID: .cursor, displayName: "Cursor", authStatus: .authenticated,
                                    todayUsage: .unavailable, weekUsage: .unavailable)
        XCTAssertNil(ProviderStatusLine.line(for: fine))
    }

    func testQuotaCaptionJudgesTheReadingNotTheRowStatus() {
        let old = Self.now.addingTimeInterval(-1800)
        XCTAssertEqual(ConfidenceSource.quotaCaption(.estimated, provider: "Claude Code", observedAt: old,
                                                     now: Self.now, refreshWindow: 300),
                       "Last reading from Claude Code, 30 min ago")
        // A recent cached Anthropic reading names Anthropic's reading, never local logs.
        XCTAssertEqual(ConfidenceSource.quotaCaption(.estimated, provider: "Claude Code", observedAt: Self.now,
                                                     now: Self.now, refreshWindow: 300),
                       "Last reading from Claude Code")
        XCTAssertNil(ConfidenceSource.quotaCaption(.providerReported, provider: "Claude Code", observedAt: old,
                                                   now: Self.now, refreshWindow: 300))
    }

    func testNamelessQuotaCaptionKeepsTheSameReadingAge() {
        XCTAssertEqual(ConfidenceSource.quotaCaption(.estimated, provider: "",
            observedAt: Self.now.addingTimeInterval(-7_200), now: Self.now, refreshWindow: 300),
            "Last reading, 2 h ago")
        XCTAssertEqual(ConfidenceSource.quotaCaption(.estimated, provider: "", observedAt: Self.now,
            now: Self.now, refreshWindow: 300), "Last reading")
        XCTAssertEqual(ConfidenceSource.quotaCaption(.estimated, provider: "", observedAt: nil,
            now: Self.now, refreshWindow: 300), "Last reading")
        XCTAssertNil(ConfidenceSource.quotaCaption(.providerReported, provider: "",
            observedAt: Self.now.addingTimeInterval(-7_200), now: Self.now, refreshWindow: 300))
    }

    func testSignInStepsNameTheCommand() {
        XCTAssertEqual(SignInSteps.text(for: .claudeCode),
                       "Sign in again: run claude in Terminal and type /login, then Retry.")
        XCTAssertNil(SignInSteps.text(for: .cursor))
    }

    // MARK: Quota empty state

    func testClaudeWithNoQuotaSourceJoinsTheNoSourceLine() {
        let snapshot = claude(status: .noQuotaSource, windows: [])
        XCTAssertTrue(QuotaGap.reportsNoSource(snapshot))
        XCTAssertEqual(QuotaGap.classify(.claudeCode, isEnabled: { _ in true }, isSyncing: false,
                                         reason: QuotaGap.reason(for: snapshot),
                                         reportsNoSource: QuotaGap.reportsNoSource(snapshot)), .noSource)
        XCTAssertFalse(QuotaGap.reportsNoSource(claude(status: .requestFailed, windows: [])))
        XCTAssertFalse(QuotaGap.reportsNoSource(nil))
    }
}

// MARK: A settings change during a sync

extension FallbackStatusTests {
    @MainActor
    func testASettingsChangeDuringASyncRunsOneMoreSync() async throws {
        let rig = try heldModel()
        defer { rig.cleanup() }
        let (model, provider) = (rig.model, rig.provider)
        let first = Task { await model.refresh() }
        await eventually { await provider.calls == 1 }
        await model.refresh(afterSettingsChange: true)
        await provider.release()
        await first.value
        let calls = await provider.calls
        XCTAssertEqual(calls, 2, "the sync that read the old setting is followed by one that reads the new one")
        XCTAssertFalse(model.isLoading)
    }

    @MainActor
    func testASecondRetryDuringASyncStartsNothing() async throws {
        let rig = try heldModel()
        defer { rig.cleanup() }
        let (model, provider) = (rig.model, rig.provider)
        let first = Task { await model.refresh() }
        await eventually { await provider.calls == 1 }
        await model.refresh()
        await provider.release()
        await first.value
        let calls = await provider.calls
        XCTAssertEqual(calls, 1)
    }

    /// The menu-bar count through two real syncs: the second is offline (Claude serves its
    /// cached quota as requestFailed), and the count keeps its value while the age turns stale.
    @MainActor
    func testAnOfflineSyncKeepsTheMenuBarCountAndMarksTheNumbersStale() async throws {
        ProviderVisibility.setHidden(false, for: .claudeCode)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let observed = Date().addingTimeInterval(-1800)
        let provider = SequenceProvider(snapshots: [
            claude(status: .eligible, windows: [window(observedAt: Date(), confidence: .providerReported)]),
            claude(status: .requestFailed, windows: [window(observedAt: observed)])
        ])
        let store = UsageStore(directory: root)
        let series = QuotaSeriesStore(directory: root)
        let engine = SyncEngine(registry: ProviderRegistry(providers: [provider]), store: store,
                                quotaSeriesStore: series, agentSnapshotWriter: AgentSnapshotWriter(directory: root),
                                watcher: FileWatcher(paths: []), evaluateThresholds: { _ in })
        let model = DashboardViewModel(syncEngine: engine, store: store,
                                       burnStateStore: BurnStateStore(directory: root), quotaSeriesStore: series,
                                       notifyBurn: { _, _ in })
        let label = MenuBarLabelModel(viewModel: model)
        await model.refresh()
        await model.refresh()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(label.todayTotal, 1_500_000)
        let dataAt = SavedAgeCopy.dataAt(lastSyncedAt: model.lastSyncedAt, snapshots: model.snapshots)
        XCTAssertEqual(dataAt, observed)
        XCTAssertTrue(SavedAgeCopy.isStale(dataAt: dataAt, now: Date(), refreshWindow: 300))
        let line = ProviderStatusLine.line(for: model.snapshot(for: .claudeCode))
        XCTAssertEqual(line?.text, "Couldn't reach Claude Code")
    }

    @MainActor
    private func heldModel() throws -> HeldRig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "tokei.queued." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let provider = HeldProvider()
        let store = UsageStore(directory: root)
        let series = QuotaSeriesStore(directory: root)
        let engine = SyncEngine(registry: ProviderRegistry(providers: [provider]), store: store,
                                quotaSeriesStore: series, agentSnapshotWriter: AgentSnapshotWriter(directory: root),
                                watcher: FileWatcher(paths: []), evaluateThresholds: { _ in })
        let model = DashboardViewModel(syncEngine: engine, store: store,
                                       burnStateStore: BurnStateStore(directory: root), quotaSeriesStore: series,
                                       burnDefaults: defaults, notifyBurn: { _, _ in })
        return HeldRig(model: model, provider: provider) {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
    }

    private func eventually(_ check: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 {
            if await check() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for async checkpoint", file: file, line: line)
    }
}

@MainActor
private struct HeldRig {
    let model: DashboardViewModel
    let provider: HeldProvider
    let cleanup: () -> Void
}

private actor CachedClaudeQuota: ClaudeUsageClient {
    let reading: ClaudeQuotaReading
    init(reading: ClaudeQuotaReading) { self.reading = reading }
    func fetchQuotaWindows() async throws -> [QuotaWindow] { reading.windows }
    func fetchQuotaReading() async throws -> ClaudeQuotaReading { reading }
}

/// Returns its snapshots in order, repeating the last.
private actor SequenceProvider: UsageProvider {
    nonisolated let id: ProviderID = .claudeCode
    nonisolated let displayName = "Claude Code"
    nonisolated let capabilities: ProviderCapabilities = [.quota]
    private var snapshots: [ProviderSnapshot]
    init(snapshots: [ProviderSnapshot]) { self.snapshots = snapshots }
    func detectAvailability() async -> ProviderAvailability { .installed }
    func authenticate() async throws -> AuthStatus { .authenticated }
    func fetchSnapshot() async throws -> ProviderSnapshot {
        snapshots.count > 1 ? snapshots.removeFirst() : snapshots[0]
    }
}

/// Holds its first fetch until released, so a test can act while a sync is running.
private actor HeldProvider: UsageProvider {
    nonisolated let id: ProviderID = .codex
    nonisolated let displayName = "fixture"
    nonisolated let capabilities: ProviderCapabilities = [.quota]
    var calls = 0
    private var held = true
    private var continuation: CheckedContinuation<Void, Never>?
    func detectAvailability() async -> ProviderAvailability { .installed }
    func authenticate() async throws -> AuthStatus { .authenticated }
    func release() { held = false; continuation?.resume(); continuation = nil }
    func fetchSnapshot() async throws -> ProviderSnapshot {
        calls += 1
        if held { await withCheckedContinuation { continuation = $0 } }
        return ProviderSnapshot(providerID: id, displayName: "Codex", authStatus: .authenticated,
                                todayUsage: .unavailable, weekUsage: .unavailable)
    }
}
