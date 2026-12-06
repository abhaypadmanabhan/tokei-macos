import XCTest
@testable import AIUsageDashboardCore

final class TargetedRefreshTests: XCTestCase {
    func testOpeningRefreshesUnwatchedProvidersAfterFifteenSeconds() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = CountingRefreshProvider(.cursor)
        let clock = RefreshClock()
        let engine = SyncEngine(
            registry: ProviderRegistry(providers: [provider]), store: UsageStore(directory: root),
            quotaSeriesStore: QuotaSeriesStore(directory: root), agentSnapshotWriter: AgentSnapshotWriter(directory: root),
            watcher: FileWatcher(paths: []), evaluateThresholds: { _ in }, now: { clock.now() }
        )
        _ = await engine.refreshAll()
        await engine.visibilityChanged(false)
        clock.advance(to: 16)
        await engine.visibilityChanged(true)
        let opened = await provider.calls
        XCTAssertEqual(opened, 2, "opening must catch up providers without watched folders")
        await engine.visibilityChanged(true)
        let unchanged = await provider.calls
        XCTAssertEqual(unchanged, 2, "a duplicate visibility notification must not refetch")
    }

    func testRootReplacementEmitsTheOtherProvidersPendingBatch() async {
        let home = URL(fileURLWithPath: "/tmp/tokei-root-replacement")
        let claude = home.appendingPathComponent(".claude/projects")
        let codex = home.appendingPathComponent(".codex/sessions")
        let changed = codex.appendingPathComponent("active.jsonl").path
        let roots = WatcherTestState(paths: [claude, codex])
        let watcher = FileWatcher(pathsProvider: { roots.paths })
        let stream = await watcher.events
        let consumer = Task { for await event in stream { roots.event = event; break } }
        defer { consumer.cancel() }
        await watcher.handleEvents(paths: [changed])
        roots.paths = [claude, codex, home.appendingPathComponent(".claude-new/projects")]
        await watcher.refreshWatchPaths()
        await watcher.flushPendingEvents()
        await eventually { roots.event != nil }
        XCTAssertEqual(roots.event?.paths, [changed], "changing roots must preserve another provider's pending event")
        await watcher.stop()
    }

    func testWatchedRootsAreResolvedOnceForTheWholeEventBatch() async {
        let home = URL(fileURLWithPath: "/tmp/tokei-root-resolutions")
        let claude = home.appendingPathComponent(".claude/projects")
        let codex = home.appendingPathComponent(".codex/sessions")
        let state = WatcherTestState(paths: [claude, codex])
        let watcher = FileWatcher(paths: state.paths, resolvePath: { state.resolve($0) })
        let paths = (0..<12).map { claude.appendingPathComponent("session-\($0).jsonl").path }
        let affected = await watcher.affectedProviders(for: .init(paths: paths))
        XCTAssertEqual(affected, [.claudeCode])
        XCTAssertEqual(state.resolutions(claude), 1, "each root should be resolved once per batch, not once per changed file")
        XCTAssertEqual(state.resolutions(codex), 1)
    }

    func testReentrantDrainsKeepOneCancellableFileDeadline() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let claudeRoot = root.appendingPathComponent(".claude/projects")
        let codexRoot = root.appendingPathComponent(".codex/sessions")
        let claudeEvent = FileWatcher.Event(path: claudeRoot.path)
        let codexEvent = FileWatcher.Event(path: codexRoot.path)
        let claude = CountingRefreshProvider(.claudeCode)
        let codex = CountingRefreshProvider(.codex)
        let clock = RefreshClock()
        let engine = SyncEngine(
            registry: ProviderRegistry(providers: [claude, codex]), store: UsageStore(directory: root),
            quotaSeriesStore: QuotaSeriesStore(directory: root), agentSnapshotWriter: AgentSnapshotWriter(directory: root),
            watcher: FileWatcher(paths: [claudeRoot, codexRoot]), evaluateThresholds: { _ in },
            sleep: { try await clock.sleep($0) }, now: { clock.now() }
        )
        await engine.visibilityChanged(false)
        await engine.handleFileEvent(claudeEvent)
        await engine.handleFileEvent(codexEvent)
        await claude.hold()
        clock.advance(to: 15)
        let first = Task { await engine.handleFileEvent(claudeEvent) }
        await eventually { await claude.calls == 2 }

        clock.advance(to: 16)
        await engine.handleFileEvent(claudeEvent)
        await eventually { clock.hasDeadline(30) }
        // Codex cancels the sleeper on entry, then joins the refresh still held by Claude.
        let second = Task { await engine.handleFileEvent(codexEvent) }
        await eventually { clock.deadlines.isEmpty }

        // Both drains are suspended. Register a deadline for them to replace when they return.
        await engine.handleFileEvent(claudeEvent)
        await eventually { clock.hasDeadline(30) }
        let originalDeadlines = clock.deadlines

        await claude.release()
        await first.value
        await second.value
        let codexCalls = await codex.calls
        XCTAssertEqual(codexCalls, 2, "the overlapping drain must refresh Codex")
        await eventually { clock.deadlines.keys.contains { originalDeadlines[$0] == nil } }
        XCTAssertEqual(Array(clock.deadlines.values), [30], "reentrant drains must cancel replaced deadlines")
        await engine.stopAutoSync()
        XCTAssertTrue(clock.deadlines.isEmpty, "stopping sync must cancel the remaining deadline")
        clock.advance(to: 100)
    }

    func testClaudeFileEventDoesNotRefreshCodex() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let claudeLogs = home.appendingPathComponent(".claude/projects")
        let codexLogs = home.appendingPathComponent(".codex/sessions")
        for directory in [claudeLogs, codexLogs] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let claude = CountingRefreshProvider(.claudeCode)
        let codex = CountingRefreshProvider(.codex)
        let output = home.appendingPathComponent("output")
        let watcher = FileWatcher(paths: [claudeLogs, codexLogs], debounceInterval: 0.05)
        let engine = SyncEngine(
            registry: ProviderRegistry(providers: [claude, codex]),
            store: UsageStore(directory: output), quotaSeriesStore: QuotaSeriesStore(directory: output),
            agentSnapshotWriter: AgentSnapshotWriter(directory: output), watcher: watcher,
            evaluateThresholds: { _ in }
        )
        _ = await engine.refreshAll()
        await engine.startAutoSync()
        try await Task.sleep(nanoseconds: 200_000_000)
        try Data("fixture".utf8).write(to: claudeLogs.appendingPathComponent("session.jsonl"))
        for _ in 0..<500 {
            if await claude.calls > 1 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let claudeCalls = await claude.calls
        let codexCalls = await codex.calls
        await engine.stopAutoSync()
        await watcher.stop()
        XCTAssertGreaterThan(claudeCalls, 1, "the real FSEvent must reach sync")
        XCTAssertEqual(codexCalls, 1, "a Claude file event must leave Codex alone")
    }

    func testHiddenWritesRunAtMostOncePerFifteenSecondsAndOpeningCatchesUp() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = home.appendingPathComponent(".claude/projects")
        let provider = CountingRefreshProvider(.claudeCode)
        let clock = RefreshClock()
        let watcher = FileWatcher(paths: [logs])
        let engine = SyncEngine(
            registry: ProviderRegistry(providers: [provider]), store: UsageStore(directory: home),
            quotaSeriesStore: QuotaSeriesStore(directory: home),
            agentSnapshotWriter: AgentSnapshotWriter(directory: home), watcher: watcher,
            evaluateThresholds: { _ in }, sleep: { try await clock.sleep($0) },
            now: { clock.now() }, isVisible: { false }
        )
        await engine.visibilityChanged(false)
        await engine.handleFileEvent(.init(path: logs.appendingPathComponent("active.jsonl").path))
        for second in 1..<15 {
            clock.advance(to: Double(second))
            await engine.handleFileEvent(.init(path: logs.path))
        }
        let beforeDeadline = await provider.calls
        XCTAssertEqual(beforeDeadline, 1)
        await eventually { clock.hasDeadline(15) }
        clock.advance(to: 15)
        await eventually { await provider.calls == 2 }
        clock.advance(to: 16)
        await engine.handleFileEvent(.init(path: logs.path))
        let stillHidden = await provider.calls
        XCTAssertEqual(stillHidden, 2)
        await engine.visibilityChanged(true)
        let opened = await provider.calls
        XCTAssertEqual(opened, 3, "opening must flush dirty providers immediately")
        await engine.stopAutoSync()
        clock.advance(to: 100)
    }

    func testTargetedAndFullRefreshProduceTheSameFixtureSnapshots() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = CountingRefreshProvider(.claudeCode)
        let codex = CountingRefreshProvider(.codex)
        let engine = SyncEngine(
            registry: ProviderRegistry(providers: [claude, codex]), store: UsageStore(directory: home),
            quotaSeriesStore: QuotaSeriesStore(directory: home),
            agentSnapshotWriter: AgentSnapshotWriter(directory: home),
            watcher: FileWatcher(paths: []), evaluateThresholds: { _ in }
        )
        _ = await engine.refreshAll()
        await claude.changeValue(42)
        let targeted = await engine.refresh(providers: [.claudeCode])
        let codexCalls = await codex.calls
        XCTAssertEqual(codexCalls, 1)
        let full = await engine.refreshAll()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        XCTAssertEqual(try encoder.encode(targeted), try encoder.encode(full))
        let saved = await UsageStore(directory: home).allSnapshots()
        XCTAssertEqual(Set(saved.map(\.providerID)), [.claudeCode, .codex], "partial refresh must preserve the saved siblings")
    }

    func testWatcherRetainsEveryProviderPathInOneBatchAndMapsSharedParents() async throws {
        let home = URL(fileURLWithPath: "/tmp/tokei-batch")
        let claude = home.appendingPathComponent(".claude/projects")
        let codex = home.appendingPathComponent(".codex/sessions")
        let watcher = FileWatcher(paths: [claude, codex])
        let stream = await watcher.events
        await watcher.handleEvents(paths: [claude.appendingPathComponent("one").path])
        await watcher.handleEvents(paths: [codex.appendingPathComponent("two").path])
        await watcher.flushPendingEvents()
        var iterator = stream.makeAsyncIterator()
        let next = await iterator.next()
        let event = try XCTUnwrap(next)
        XCTAssertEqual(event.paths.count, 2)
        let targeted = await watcher.affectedProviders(for: event)
        let shared = await watcher.affectedProviders(for: .init(path: home.path))
        let unknown = await watcher.affectedProviders(for: .init(path: home.path + "-other"))
        let dropped = await watcher.affectedProviders(for: .init(paths: [claude.path], requiresFullRescan: true))
        XCTAssertEqual(targeted, [.claudeCode, .codex])
        XCTAssertEqual(shared, [.claudeCode, .codex])
        XCTAssertNil(unknown)
        XCTAssertNil(dropped)
        await watcher.stop()
    }

    func testRealParserNumbersMatchBetweenTargetedAndFullRefresh() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let claudeFile = root.appendingPathComponent(".claude/projects/fixture/session.jsonl")
        let clineFile = root.appendingPathComponent(".cline/data/sessions/fixture/fixture.messages.json")
        for file in [claudeFile, clineFile] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try Data((ClaudeFixtures.usageLine(id: "initial", output: 10) + "\n").utf8).write(to: claudeFile)
        try Data(ClineFixtures.cacheSession.utf8).write(to: clineFile)
        let suite = "tokei.targeted.fixture." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "claudeNetworkUsageEnabled")
        let output = root.appendingPathComponent("output")
        let engine = SyncEngine(
            registry: ProviderRegistry(providers: [
                ClaudeCodeProvider(claudeDirectoryURL: root.appendingPathComponent(".claude"), userDefaults: defaults),
                ClineProvider(clineDirectory: root.appendingPathComponent(".cline"))
            ]), store: UsageStore(directory: output), quotaSeriesStore: QuotaSeriesStore(directory: output),
            agentSnapshotWriter: AgentSnapshotWriter(directory: output), watcher: FileWatcher(paths: []),
            evaluateThresholds: { _ in }
        )
        _ = await engine.refreshAll()
        let handle = try FileHandle(forWritingTo: claudeFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((ClaudeFixtures.usageLine(id: "appended", output: 42) + "\n").utf8))
        try handle.close()
        let targeted = await engine.refresh(providers: [.claudeCode])
        let full = await engine.refreshAll()
        XCTAssertEqual(targeted.map(\.providerID), full.map(\.providerID))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for (partial, complete) in zip(targeted, full) {
            let partialUsage: [TokenUsage?] = [partial.todayUsage, partial.weekUsage, partial.monthUsage, partial.lifetimeUsage]
            let completeUsage: [TokenUsage?] = [complete.todayUsage, complete.weekUsage, complete.monthUsage, complete.lifetimeUsage]
            XCTAssertEqual(try encoder.encode(partialUsage), try encoder.encode(completeUsage))
            XCTAssertEqual(partial.dailyTotals, complete.dailyTotals)
            XCTAssertEqual(partial.hourlyTotals, complete.hourlyTotals)
        }
        let claude = try XCTUnwrap(targeted.first { $0.providerID == .claudeCode })
        XCTAssertEqual(claude.lifetimeUsage?.outputTokens, 52, "the appended record must actually be present")
    }
}

private extension TargetedRefreshTests {
    func eventually(_ check: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 {
            if await check() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Missing refresh checkpoint", file: file, line: line)
    }
}

private actor CountingRefreshProvider: UsageProvider {
    nonisolated let id: ProviderID
    nonisolated let displayName = "Fixture"
    nonisolated let capabilities: ProviderCapabilities = [.localLog]
    var calls = 0
    private var value = 1
    private var held = false
    private var continuation: CheckedContinuation<Void, Never>?
    init(_ id: ProviderID) { self.id = id }
    func detectAvailability() async -> ProviderAvailability { .installed }
    func authenticate() async throws -> AuthStatus { .unknown }
    func changeValue(_ value: Int) { self.value = value }
    func hold() { held = true }
    func release() { held = false; continuation?.resume(); continuation = nil }
    func fetchSnapshot() async throws -> ProviderSnapshot {
        calls += 1
        if held { await withCheckedContinuation { continuation = $0 } }
        return ProviderSnapshot(providerID: id, displayName: displayName, authStatus: .unknown,
                                todayUsage: TokenUsage(inputTokens: value, confidence: .localParsed),
                                weekUsage: .unavailable)
    }
}

/// Both the clock and sleepers advance from the test; wall-clock sleeps never
/// stand in for fifteen seconds. Cancellation removes each abandoned deadline.
private final class RefreshClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: TimeInterval = 0
    private var waits: [UUID: (TimeInterval, CheckedContinuation<Void, Error>)] = [:]
    var deadlines: [UUID: TimeInterval] { lock.withLock { waits.mapValues { $0.0 } } }
    func now() -> Date { lock.withLock { Date(timeIntervalSince1970: instant) } }
    func hasDeadline(_ deadline: TimeInterval) -> Bool { lock.withLock { waits.values.contains { $0.0 == deadline } } }
    func sleep(_ interval: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock {
                    if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                    else { waits[id] = (instant + interval, continuation) }
                }
            }
        }, onCancel: { self.cancel(id) })
    }
    private func cancel(_ id: UUID) {
        let continuation = lock.withLock { waits.removeValue(forKey: id)?.1 }
        continuation?.resume(throwing: CancellationError())
    }
    func advance(to value: TimeInterval) {
        let ready = lock.withLock {
            instant = value
            let ids = waits.keys.filter { waits[$0]!.0 <= instant }
            return ids.compactMap { waits.removeValue(forKey: $0)?.1 }
        }
        for continuation in ready { continuation.resume() }
    }
}

private final class WatcherTestState: @unchecked Sendable {
    private let lock = NSLock()
    private var storedPaths: [URL]
    private var storedEvent: FileWatcher.Event?
    private var counts: [String: Int] = [:]
    init(paths: [URL]) { storedPaths = paths }
    var paths: [URL] {
        get { lock.withLock { storedPaths } }
        set { lock.withLock { storedPaths = newValue } }
    }
    var event: FileWatcher.Event? {
        get { lock.withLock { storedEvent } }
        set { lock.withLock { storedEvent = newValue } }
    }
    func resolve(_ url: URL) -> String {
        lock.withLock { counts[url.path, default: 0] += 1 }
        return url.path
    }
    func resolutions(_ url: URL) -> Int { lock.withLock { counts[url.path, default: 0] } }
}
