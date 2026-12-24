import XCTest
@testable import AIUsageDashboardCore

final class QuotaSeriesStoreTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUp() {
        super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(
            at: tempDirectory,
            withIntermediateDirectories: true
        )
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDirectory)
        super.tearDown()
    }

    func testAppendReloadRoundTripAndReadFilters() async throws {
        let clock = TestClock(isoDate("2026-07-09T12:00:00Z"))
        let store = QuotaSeriesStore(
            now: clock.now,
            directory: tempDirectory,
            retentionLimit: 10
        )

        await store.append(from: [snapshot(windows: [
            window(.weekly, providerID: .codex, used: 25, limit: 100, sampledBucket: "codex-weekly")
        ])])
        clock.set(isoDate("2026-07-09T12:05:00Z"))
        await store.append(from: [snapshot(windows: [
            window(.weekly, providerID: .codex, used: 35, limit: 100, sampledBucket: "codex-weekly"),
            window(.session, providerID: .codex, used: 5, limit: 100, sampledBucket: "codex-session"),
            window(.weekly, providerID: .cursor, used: 40, limit: 100, sampledBucket: "cursor-weekly")
        ])])

        let reloaded = QuotaSeriesStore(directory: tempDirectory, retentionLimit: 10)
        let samples = await reloaded.samples(
            for: .codex,
            windowType: .weekly,
            since: isoDate("2026-07-09T12:01:00Z")
        )

        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(samples[0].providerID, .codex)
        XCTAssertEqual(samples[0].windowType, .weekly)
        XCTAssertEqual(samples[0].bucketKey, "codex-weekly")
        XCTAssertEqual(samples[0].usedPercent, 35, accuracy: 0.0001)
        XCTAssertEqual(samples[0].used, 35, accuracy: 0.0001)
        XCTAssertEqual(samples[0].limit, 100, accuracy: 0.0001)
        XCTAssertEqual(samples[0].sampledAt, isoDate("2026-07-09T12:05:00Z"))
    }

    func testConsecutiveIdenticalSamplesCollapse() async {
        let clock = TestClock(isoDate("2026-07-09T12:00:00Z"))
        let store = QuotaSeriesStore(
            now: clock.now,
            directory: tempDirectory,
            retentionLimit: 10
        )
        let quotaWindow = window(.weekly, providerID: .codex, used: 25, limit: 100, sampledBucket: "codex-weekly")

        await store.append(from: [snapshot(windows: [quotaWindow])])
        clock.set(isoDate("2026-07-09T12:05:00Z"))
        await store.append(from: [snapshot(windows: [quotaWindow])])

        let samples = await store.samples(for: .codex, windowType: .weekly, since: nil)
        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(samples[0].sampledAt, isoDate("2026-07-09T12:00:00Z"))
    }

    func testRetentionLimitKeepsNewestSamples() async {
        let clock = TestClock(isoDate("2026-07-09T12:00:00Z"))
        let store = QuotaSeriesStore(
            now: clock.now,
            directory: tempDirectory,
            retentionLimit: 3
        )

        for percent in [10.0, 20.0, 30.0, 40.0, 50.0] {
            await store.append(from: [snapshot(windows: [
                window(.weekly, providerID: .codex, used: percent, limit: 100, sampledBucket: "codex-weekly")
            ])])
            clock.advance(by: 3600)
        }

        let samples = await store.samples(for: .codex, windowType: .weekly, since: nil)
        XCTAssertEqual(samples.map(\.usedPercent), [30, 40, 50])
    }

    func testPerSeriesRetentionDoesNotLetNoisySeriesEvictAnother() async {
        let clock = TestClock(isoDate("2026-07-09T12:00:00Z"))
        let store = QuotaSeriesStore(
            now: clock.now,
            directory: tempDirectory,
            retentionLimit: 100,
            perSeriesRetentionLimit: 5
        )

        // Slow series: 3 samples interleaved across the run.
        let slowBucket = "slow-weekly"
        let slowTimes = [0, 3600, 7200]
        // Fast series: 10 samples, one every hour.
        for fastTick in 0..<10 {
            clock.set(isoDate("2026-07-09T12:00:00Z").addingTimeInterval(TimeInterval(fastTick * 3600)))
            if fastTick < slowTimes.count {
                let slowTick = slowTimes[fastTick]
                clock.set(isoDate("2026-07-09T12:00:00Z").addingTimeInterval(TimeInterval(slowTick)))
                await store.append(from: [snapshot(windows: [
                    window(.weekly, providerID: .codex, used: 10 + Double(slowTick), limit: 100, sampledBucket: slowBucket),
                    window(.weekly, providerID: .codex, used: Double(fastTick), limit: 100, sampledBucket: "fast-weekly")
                ])])
            } else {
                await store.append(from: [snapshot(windows: [
                    window(.weekly, providerID: .codex, used: Double(fastTick), limit: 100, sampledBucket: "fast-weekly")
                ])])
            }
        }

        let slowSamples = await store.samples(for: .codex, windowType: .weekly, since: nil)
            .filter { $0.bucketKey == slowBucket }
        XCTAssertEqual(slowSamples.count, 3, "slow series rows must survive the fast series")

        let fastSamples = await store.samples(for: .codex, windowType: .weekly, since: nil)
            .filter { $0.bucketKey == "fast-weekly" }
        XCTAssertEqual(fastSamples.count, 5, "fast series must be capped at perSeriesRetentionLimit")
    }

    func testPerSeriesRetentionRoundTripPreservesCaps() async throws {
        let clock = TestClock(isoDate("2026-07-09T12:00:00Z"))
        let store = QuotaSeriesStore(
            now: clock.now,
            directory: tempDirectory,
            retentionLimit: 100,
            perSeriesRetentionLimit: 3
        )

        for tick in 0..<5 {
            clock.set(isoDate("2026-07-09T12:00:00Z").addingTimeInterval(TimeInterval(tick * 3600)))
            await store.append(from: [snapshot(windows: [
                window(.weekly, providerID: .codex, used: Double(tick), limit: 100, sampledBucket: "codex-weekly")
            ])])
        }

        let reloaded = QuotaSeriesStore(directory: tempDirectory, retentionLimit: 100, perSeriesRetentionLimit: 3)
        let samples = await reloaded.samples(for: .codex, windowType: .weekly, since: nil)
        XCTAssertEqual(samples.map(\.used), [2, 3, 4])
    }

    func testAtomicWriteSurvivesLeftoverTempFile() async throws {
        let fileURL = tempDirectory.appendingPathComponent("quota-series.json")
        let tempURL = tempDirectory.appendingPathComponent(".quota-series.json.crash.tmp")
        try quotaSeriesFixture.write(to: fileURL, atomically: true, encoding: .utf8)
        try #"{"samples":["partial"]}"#.write(to: tempURL, atomically: true, encoding: .utf8)

        let store = QuotaSeriesStore(directory: tempDirectory, retentionLimit: 10)
        let existing = await store.samples(for: .codex, windowType: .weekly, since: nil)

        XCTAssertEqual(existing.count, 1)
        XCTAssertEqual(existing[0].usedPercent, 25, accuracy: 0.0001)
        XCTAssertEqual(existing[0].sampledAt, isoDate("2026-07-09T12:00:00Z"))
    }

}

extension QuotaSeriesStoreTests {
    func testChangedReadingsReplaceWithinHourAndAppendAcrossUTCHours() async {
        let start = isoDate("2026-07-09T12:00:00Z")
        let clock = TestClock(start)
        let store = QuotaSeriesStore(now: clock.now, directory: tempDirectory)
        for tick in 0..<120 {
            clock.set(start.addingTimeInterval(Double(tick * 60)))
            await store.append(from: [snapshot(windows: [
                window(.weekly, providerID: .codex, used: Double(tick), limit: 200, sampledBucket: "weekly")
            ])])
        }
        let rows = await store.allSamples()
        XCTAssertEqual(rows.map(\.used), [59, 119])
        let reloaded = QuotaSeriesStore(directory: tempDirectory)
        let loaded = await reloaded.allSamples()
        XCTAssertEqual(loaded, rows)
    }

    func testUnchangedReadingStillHasRecentHistoryAfterEightDays() async {
        let start = isoDate("2026-07-01T00:00:00Z")
        let clock = TestClock(start)
        let store = QuotaSeriesStore(now: clock.now, directory: tempDirectory)
        let reading = window(.weekly, providerID: .codex, used: 25, limit: 100, sampledBucket: "weekly")
        for hour in 0...192 {
            clock.set(start.addingTimeInterval(Double(hour * 3600)))
            await store.append(from: [snapshot(windows: [reading])])
        }
        let recent = await store.allSamples(since: clock.now().addingTimeInterval(-7 * 86400))
        XCTAssertEqual(recent.count, 169)
        let metric = PaidCapacityUsed.calculate(snapshots: [snapshot(windows: [reading])],
                                                samples: recent, now: clock.now())
        XCTAssertEqual(metric.usedPercent, 25)
    }

    func testDenseFileCompactsFourteenDaysAtEveryCadenceAndFortySeries() async throws {
        let start = isoDate("2026-07-01T00:00:00Z")
        // Loading exercises the same compaction rule without millions of atomic disk writes.
        for (cadence, seconds, seriesCount) in [(300, 14 * 86400, 1), (15, 14 * 86400, 1),
                                               (1, 3 * 3600, 1), (300, 14 * 86400, 40)] {
            let dense = fixture(start: start, cadence: cadence, seconds: seconds, seriesCount: seriesCount)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(HistoryFixture(version: 2, samples: dense))
            let name = "fixture-\(cadence)-\(seriesCount).json"
            try data.write(to: tempDirectory.appendingPathComponent(name))
            let store = QuotaSeriesStore(directory: tempDirectory, fileName: name)
            let compacted = await store.allSamples()
            for series in 0..<seriesCount {
                let rows = compacted.filter { $0.bucketKey == "fixture-\(series)" }
                XCTAssertEqual(rows.count, seconds / 3600 + max(0, (seconds - 1801) / 18000))
                XCTAssertLessThan(try XCTUnwrap(rows.first).sampledAt.timeIntervalSince(start), 3600)
                XCTAssertEqual(rows.last?.sampledAt, start.addingTimeInterval(Double(seconds - cadence)))
            }
            let compactData = try encoder.encode(HistoryFixture(version: 2, samples: compacted))
            print("HISTORY cadence=\(cadence) series=\(seriesCount) "
                  + "denseRows=\(dense.count) denseBytes=\(data.count) "
                  + "compactRows=\(compacted.count) compactBytes=\(compactData.count)")
            // Persist the compacted load, then verify another load preserves it.
            let reloadedName = "reloaded-" + name
            try compactData.write(to: tempDirectory.appendingPathComponent(reloadedName))
            let reloaded = QuotaSeriesStore(directory: tempDirectory, fileName: reloadedName)
            let loaded = await reloaded.allSamples()
            XCTAssertEqual(Set(loaded.map { "\($0.bucketKey):\($0.sampledAt):\($0.used)" }),
                           Set(compacted.map { "\($0.bucketKey):\($0.sampledAt):\($0.used)" }))
            if seriesCount == 1 {
                let windows = [window(.session, providerID: .codex, used: 50, limit: 100,
                                      sampledBucket: "fixture-0")]
                let end = start.addingTimeInterval(Double(seconds))
                let before = PaidCapacityUsed.calculate(snapshots: [snapshot(windows: windows)],
                                                        samples: dense, now: end)
                let after = PaidCapacityUsed.calculate(snapshots: [snapshot(windows: windows)],
                                                       samples: compacted, now: end)
                XCTAssertNotNil(before.usedPercent)
                XCTAssertEqual(before.usedPercent, after.usedPercent)
            }
        }
    }

    func testFourteenDaysOfLiveFiveMinuteWritesSurviveReload() async throws {
        let start = isoDate("2026-07-01T00:00:00Z")
        let clock = TestClock(start)
        let store = QuotaSeriesStore(now: clock.now, directory: tempDirectory)
        let dense = fixture(start: start, cadence: 300, seconds: 14 * 86400, seriesCount: 1)
        for sample in dense {
            clock.set(sample.sampledAt)
            let reading = QuotaWindow(providerID: .codex, type: .session, used: sample.used, limit: 100,
                                      resetAt: sample.resetAt, confidence: .providerReported,
                                      source: "test", bucketKey: sample.bucketKey)
            await store.append(from: [snapshot(windows: [reading])])
        }
        let rows = await store.allSamples()
        XCTAssertEqual(rows.count, 403)
        XCTAssertEqual(rows.first?.sampledAt, start.addingTimeInterval(3300))
        let reloaded = QuotaSeriesStore(directory: tempDirectory)
        let loaded = await reloaded.allSamples()
        XCTAssertEqual(loaded, rows)
        let bytes = try Data(contentsOf: tempDirectory.appendingPathComponent("quota-series.json")).count
        print("HISTORY live300 rows=\(rows.count) persistedBytes=\(bytes)")
    }

    func testResetWithinHourPreservesFinalReadingButPastResetDoesNotGrow() async {
        let start = isoDate("2026-07-09T12:00:00Z")
        let clock = TestClock(start)
        let store = QuotaSeriesStore(now: clock.now, directory: tempDirectory)
        for tick in 0..<60 {
            clock.set(start.addingTimeInterval(Double(tick * 60)))
            let reading = QuotaWindow(providerID: .codex, type: .session, used: Double(tick), limit: 100,
                                      resetAt: start.addingTimeInterval(1800), confidence: .providerReported,
                                      source: "test", bucketKey: "reset")
            await store.append(from: [snapshot(windows: [reading])])
        }
        let rows = await store.allSamples()
        XCTAssertEqual(rows.map(\.used), [29, 59])
        let reloaded = QuotaSeriesStore(directory: tempDirectory)
        let loaded = await reloaded.allSamples()
        XCTAssertEqual(loaded, rows)
    }

    private struct HistoryFixture: Codable {
        let version: Int
        let samples: [QuotaSample]
    }

    private func fixture(start: Date, cadence: Int, seconds: Int, seriesCount: Int) -> [QuotaSample] {
        stride(from: 0, to: seconds, by: cadence).flatMap { tick in
            (0..<seriesCount).map { series in
                QuotaSample(providerID: .codex, windowType: .session, bucketKey: "fixture-\(series)",
                            usedPercent: Double(tick % 18000) / 180, used: Double(tick % 18000) / 180,
                            limit: 100,
                            resetAt: start.addingTimeInterval(Double((max(0, tick - 1800) / 18000 + 1) * 18000 + 1800)),
                            sampledAt: start.addingTimeInterval(Double(tick)))
            }
        }
    }

    private func snapshot(windows: [QuotaWindow]) -> ProviderSnapshot {
        ProviderSnapshot(
            providerID: windows.first?.providerID ?? .codex,
            displayName: "Test",
            authStatus: .authenticated,
            quotaWindows: windows,
            todayUsage: .unavailable,
            weekUsage: .unavailable
        )
    }

    private func window(
        _ type: QuotaWindowType,
        providerID: ProviderID,
        used: Double,
        limit: Double,
        sampledBucket: String
    ) -> QuotaWindow {
        QuotaWindow(
            providerID: providerID,
            type: type,
            used: used,
            limit: limit,
            remaining: limit - used,
            resetAt: isoDate("2026-07-10T00:00:00Z"),
            confidence: .providerReported,
            source: "test",
            bucketKey: sampledBucket
        )
    }

    private func isoDate(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private var quotaSeriesFixture: String {
        """
        {
          "version" : 1,
          "samples" : [
            {
              "providerID" : "codex",
              "windowType" : "weekly",
              "bucketKey" : "codex-weekly",
              "usedPercent" : 25,
              "used" : 25,
              "limit" : 100,
              "resetAt" : "2026-07-10T00:00:00Z",
              "sampledAt" : "2026-07-09T12:00:00Z"
            }
          ]
        }
        """
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ value: Date) {
        self.value = value
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ value: Date) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        value = value.addingTimeInterval(interval)
        lock.unlock()
    }
}
