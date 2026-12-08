import os
import XCTest
@testable import AIUsageDashboardCore

final class ParseCachePersistenceBackoffTests: XCTestCase {
    private var root: URL!
    private let reference = Date(timeIntervalSince1970: 1_788_777_600)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testClaudeOversizedSaveBacksOffAndThenRetries() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let cacheURL = root.appendingPathComponent("claude.plist")
        let now = reference
        let parser = ClaudeJSONLParser(calendar: calendar, now: { now }, cacheURL: cacheURL)
        let log = root.appendingPathComponent("claude.jsonl")
        try Data(ClaudeFixtures.assistantLine.utf8).write(to: log)
        _ = await parser.parse(logSources: [LogSource(providerID: .claudeCode, url: log)])
        let entries = await parser.fileCache
        let entry = try XCTUnwrap(entries.values.first)
        let good = try Data(contentsOf: cacheURL)
        let failedAt = reference.addingTimeInterval(300)
        await parser.checkpointFixture([String(repeating: "x", count: 64 * 1024 * 1024): entry], at: failedAt)
        XCTAssertEqual(try Data(contentsOf: cacheURL), good, "Oversize must preserve the previous checkpoint.")
        for seconds in [1.0, 299.0] {
            await parser.checkpointFixture(["changed": entry], at: failedAt.addingTimeInterval(seconds))
            XCTAssertEqual(try Data(contentsOf: cacheURL), good,
                           "Failed oversized saves must throttle the next watcher refresh before encoding again.")
        }
        await parser.checkpointFixture(["changed": entry], at: failedAt.addingTimeInterval(300))
        let saved = try XCTUnwrap(ParseCacheStore.load([String: ClaudeJSONLParser.FileCacheEntry].self,
            from: cacheURL, calendar: ParseCacheCalendarIdentity(calendar)))
        XCTAssertEqual(Set(saved.keys), ["changed"], "A failed save must remain dirty for a later retry.")
    }

    func testCodexOversizedSaveBacksOffAndThenRetries() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let cacheURL = root.appendingPathComponent("codex.plist")
        let clock = OSAllocatedUnfairLock(initialState: reference)
        let parser = CodexJSONLParser(calendar: calendar, now: { clock.withLock { $0 } }, cacheURL: cacheURL)
        let log = root.appendingPathComponent("codex.jsonl")
        try Data(CodexFixtures.twoTokenCountEvents().utf8).write(to: log)
        _ = await parser.parse(logSources: [LogSource(providerID: .codex, url: log)])
        let entries = await parser.fileCache
        let entry = try XCTUnwrap(entries.values.first)
        let good = try Data(contentsOf: cacheURL)
        let failedAt = reference.addingTimeInterval(300)
        clock.withLock { $0 = failedAt }
        await parser.checkpointFixture([String(repeating: "x", count: 64 * 1024 * 1024): entry])
        XCTAssertEqual(try Data(contentsOf: cacheURL), good, "Oversize must preserve the previous checkpoint.")
        for seconds in [1.0, 299.0] {
            clock.withLock { $0 = failedAt.addingTimeInterval(seconds) }
            await parser.checkpointFixture(["changed": entry])
            XCTAssertEqual(try Data(contentsOf: cacheURL), good,
                           "Codex must also back off before re-encoding a failed oversized cache.")
        }
        clock.withLock { $0 = failedAt.addingTimeInterval(300) }
        await parser.checkpointFixture(["changed": entry])
        let saved = try XCTUnwrap(ParseCacheStore.load([String: CodexJSONLParser.FileCacheEntry].self,
            from: cacheURL, calendar: ParseCacheCalendarIdentity(calendar)))
        XCTAssertEqual(Set(saved.keys), ["changed"])
    }
}

private extension ClaudeJSONLParser {
    func checkpointFixture(_ entries: [String: FileCacheEntry], at time: Date) {
        fileCache = entries
        didMutateFileCache()
        persistCache(generation: fileCacheGeneration, now: time)
    }
}

private extension CodexJSONLParser {
    func checkpointFixture(_ entries: [String: FileCacheEntry]) {
        fileCache = entries
        persistCache()
    }
}
