import XCTest
@testable import AIUsageDashboardCore

private actor QuotaRefreshSleeper {
    var intervals: [TimeInterval] = []
    private var continuation: CheckedContinuation<Void, Error>?
    func sleep(_ interval: TimeInterval) async throws {
        intervals.append(interval)
        try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func tick() { continuation?.resume(); continuation = nil }
}

private actor QuotaRefreshProvider: UsageProvider {
    nonisolated let id: ProviderID = .codex
    nonisolated let displayName = "fixture"
    nonisolated let capabilities: ProviderCapabilities = [.quota]
    var calls = 0
    private var value = 1
    func changeValue() { value = 2 }
    private var held = false
    private var continuation: CheckedContinuation<Void, Never>?
    func detectAvailability() async -> ProviderAvailability { .installed }
    func authenticate() async throws -> AuthStatus { .authenticated }
    func hold() { held = true }
    func release() { held = false; continuation?.resume(); continuation = nil }
    func fetchSnapshot() async throws -> ProviderSnapshot {
        calls += 1
        let fetchedValue = value
        if held { await withCheckedContinuation { continuation = $0 } }
        return ProviderSnapshot(providerID: id, displayName: "value-\(fetchedValue)", authStatus: .authenticated,
                                todayUsage: .unavailable, weekUsage: .unavailable)
    }
}

private struct RoutingQuotaProvider: UsageProvider {
    let id: ProviderID = .codex
    let displayName = "fixture"
    let capabilities: ProviderCapabilities = [.quota]
    let snapshot: ProviderSnapshot
    func detectAvailability() async -> ProviderAvailability { .installed }
    func authenticate() async throws -> AuthStatus { .authenticated }
    func fetchSnapshot() async throws -> ProviderSnapshot { snapshot }
}

final class SyncEngineQuotaRefreshTests: XCTestCase {
    func testRoutingPreferenceRepublishPreservesStoredPaidCapacity() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = UserDefaults.standard
        let previous = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(previous, forName: UserDefaults.argumentDomain) }
        var arguments = previous
        arguments[RoutingPreferences.excludedProvidersKey] = [String]()
        arguments[RoutingPreferences.skippedProvidersKey] = [String: Double]()
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let now = Date()
        let reading = ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
            quotaWindows: [QuotaWindow(providerID: .codex, type: .weekly, used: 54, limit: 100,
                resetAt: now.addingTimeInterval(3600), confidence: .providerReported,
                source: "fixture", observedAt: now)],
            todayUsage: .unavailable, weekUsage: .unavailable)
        let series = QuotaSeriesStore(now: { now }, directory: directory)
        await series.append(from: [reading])
        let writer = AgentSnapshotWriter(directory: directory)
        let engine = SyncEngine(registry: ProviderRegistry(providers: [RoutingQuotaProvider(snapshot: reading)]),
            store: UsageStore(directory: directory), quotaSeriesStore: series, agentSnapshotWriter: writer,
            watcher: FileWatcher(paths: [directory]), evaluateThresholds: { _ in }, now: { now })
        _ = await engine.refreshAll()
        let url = await writer.location
        let before = try AgentSnapshot.makeDecoder().decode(AgentSnapshot.self, from: Data(contentsOf: url))
        XCTAssertEqual(before.paidCapacityUsed?.usedPercent, 54)
        XCTAssertEqual(before.route?.rows.map(\.provider), ["codex"])
        for excluded: Set<ProviderID> in [[.codex], []] {
            RoutingPreferences.save(excluded)
            await engine.publishRoutingPreferences()
            let after = try AgentSnapshot.makeDecoder().decode(AgentSnapshot.self, from: Data(contentsOf: url))
            XCTAssertEqual(after.paidCapacityUsed?.usedPercent, before.paidCapacityUsed?.usedPercent)
            XCTAssertEqual(after.route?.rows.map(\.provider), excluded.isEmpty ? ["codex"] : [])
        }
    }

    private func engine(directory: URL, provider: QuotaRefreshProvider, sleeper: QuotaRefreshSleeper) -> SyncEngine {
        SyncEngine(registry: ProviderRegistry(providers: [provider]),
                   store: UsageStore(directory: directory), quotaSeriesStore: QuotaSeriesStore(directory: directory),
                   agentSnapshotWriter: AgentSnapshotWriter(directory: directory),
                   watcher: FileWatcher(paths: [directory]), evaluateThresholds: { _ in },
                   sleep: { try await sleeper.sleep($0) })
    }

    private func eventually(_ check: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<100 {
            if await check() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for async checkpoint", file: file, line: line)
    }

    func testFiveMinuteClockRefreshesAndStopCancelsNextTick() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = QuotaRefreshProvider()
        let sleeper = QuotaRefreshSleeper()
        let engine = engine(directory: directory, provider: provider, sleeper: sleeper)
        await engine.startAutoSync()
        await engine.startAutoSync()
        await eventually { await sleeper.intervals.count == 1 }
        let intervals = await sleeper.intervals
        XCTAssertEqual(intervals, [300])
        await sleeper.tick()
        await eventually { await sleeper.intervals.count == 2 }
        let calls = await provider.calls
        XCTAssertEqual(calls, 1)
        await engine.stopAutoSync()
        await sleeper.tick()
        try? await Task.sleep(nanoseconds: 30_000_000)
        let stoppedCalls = await provider.calls
        XCTAssertEqual(stoppedCalls, 1)
    }

    func testTimerAndConcurrentRefreshGetOneTrailingResult() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = QuotaRefreshProvider()
        let sleeper = QuotaRefreshSleeper()
        let engine = engine(directory: directory, provider: provider, sleeper: sleeper)
        await provider.hold()
        let first = Task { await engine.refreshAll() }
        await eventually { await provider.calls == 1 }
        await engine.startAutoSync()
        await eventually { await sleeper.intervals.count == 1 }
        await sleeper.tick()
        await provider.changeValue()
        let second = Task { await engine.refreshAll() }
        let third = Task { await engine.refreshAll() }
        try? await Task.sleep(nanoseconds: 30_000_000)
        let concurrentCalls = await provider.calls
        XCTAssertEqual(concurrentCalls, 1)
        await provider.release()
        _ = await first.value
        let changed = await second.value
        let alsoChanged = await third.value
        XCTAssertEqual(changed.first?.displayName, "value-2")
        XCTAssertEqual(alsoChanged.first?.displayName, "value-2")
        let releasedCalls = await provider.calls
        XCTAssertEqual(releasedCalls, 2)
        await eventually { await sleeper.intervals.count == 2 }
        await engine.stopAutoSync()
        await sleeper.tick()
    }
}
