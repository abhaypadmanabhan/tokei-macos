import CryptoKit
import XCTest
@testable import AIUsageDashboardCore

final class CodexPersistentCacheTests: XCTestCase {
    private var root: URL!
    private var calendar: Calendar!
    private var reference: Date!
    private var cacheURL: URL { root.appendingPathComponent("cache/codex.plist") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        reference = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-29T12:00:00Z"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func parser(persist: Bool = true, calendar: Calendar? = nil) -> CodexJSONLParser {
        let now = reference!
        return CodexJSONLParser(calendar: calendar ?? self.calendar, now: { now },
                               cacheURL: persist ? cacheURL : nil)
    }

    private func fixture() throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "usage.jsonl", withExtension: "zst"))
        return try Data(contentsOf: url)
    }

    private func write(_ name: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func sources(_ urls: [URL]) -> [LogSource] {
        urls.map { LogSource(providerID: .codex, url: $0, sessionID: $0.lastPathComponent) }
    }

    private func assertUsage(_ actual: TokenUsage, _ expected: TokenUsage,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual([actual.inputTokens, actual.outputTokens, actual.cacheReadTokens,
                        actual.cacheCreationTokens, actual.cacheCreation1hTokens, actual.reasoningTokens],
                       [expected.inputTokens, expected.outputTokens, expected.cacheReadTokens,
                        expected.cacheCreationTokens, expected.cacheCreation1hTokens, expected.reasoningTokens],
                       file: file, line: line)
        XCTAssertEqual(actual.confidence, expected.confidence, file: file, line: line)
    }

    private func assertModels(_ actual: [String: TokenUsage], _ expected: [String: TokenUsage]) {
        XCTAssertEqual(Set(actual.keys), Set(expected.keys))
        for (key, value) in expected {
            if let actual = actual[key] { assertUsage(actual, value) }
        }
    }

    private func assertAggregate(_ actual: CodexJSONLParser.AggregateUsage,
                                 _ expected: CodexJSONLParser.AggregateUsage) throws {
        assertUsage(actual.today, expected.today)
        assertUsage(actual.week, expected.week)
        assertUsage(actual.month, expected.month)
        assertUsage(actual.lifetime, expected.lifetime)
        XCTAssertEqual(actual.dailyTotals, expected.dailyTotals)
        XCTAssertEqual(actual.hourlyTotals, expected.hourlyTotals)
        XCTAssertEqual(Set(actual.dailyUsage.keys), Set(expected.dailyUsage.keys))
        for (day, usage) in expected.dailyUsage {
            if let actual = actual.dailyUsage[day] { assertUsage(actual, usage) }
        }
        XCTAssertEqual(Set(actual.dailyModelUsage.keys), Set(expected.dailyModelUsage.keys))
        for (day, models) in expected.dailyModelUsage {
            assertModels(actual.dailyModelUsage[day, default: [:]], models)
        }
        assertModels(actual.lifetimeModelUsage, expected.lifetimeModelUsage)
        XCTAssertEqual(actual.deltaReportedTotalTokens, expected.deltaReportedTotalTokens)
        XCTAssertEqual(actual.finalReportedTotalTokens, expected.finalReportedTotalTokens)
        XCTAssertEqual(actual.todayStart, expected.todayStart)
        XCTAssertEqual(actual.files.map(\.firstEventAt), expected.files.map(\.firstEventAt))
        XCTAssertEqual(actual.files.map(\.lastEventAt), expected.files.map(\.lastEventAt))
        XCTAssertEqual(actual.warnings.map(\.message), expected.warnings.map(\.message))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(try encoder.encode(actual.quotaWindows), try encoder.encode(expected.quotaWindows))
    }

    // Remove only this fixture's process-wide decode result without changing its fingerprint.
    private func forgetCompressedFixture(_ url: URL) async throws {
        let held = root.appendingPathComponent("held.zst")
        try FileManager.default.moveItem(at: url, to: held)
        await CodexCompressedLogCache.shared.prune()
        try FileManager.default.moveItem(at: held, to: url)
    }

    func testRelaunchReusesPlainAndCompressedAggregatesWithoutDecode() async throws {
        let data = try fixture()
        let plain = try write("plain.jsonl", ZstdDecoder.decode(data))
        let compressed = try write("compressed.jsonl.zst", data)
        let logs = sources([plain, compressed])
        let first = await parser().parse(logSources: logs)
        try await forgetCompressedFixture(compressed)
        let relaunched = parser()
        let second = await relaunched.parse(logSources: logs)
        try assertAggregate(second, first)
        XCTAssertEqual(second.lifetime.totalTokens, 300)
        let reads = await relaunched.fileReadCountForTesting()
        let decodeSeconds = await relaunched.compressedDecodeSecondsForTesting()
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(decodeSeconds, 0)
    }

    func testRelaunchAppendsCreatesPrunesAndRejectsRotation() async throws {
        let data = try ZstdDecoder.decode(fixture())
        let append = try write("append.jsonl", data)
        let rotated = try write("rotated.jsonl", data)
        let removed = try write("removed.jsonl", data)
        _ = await parser().parse(logSources: sources([append, rotated, removed]))
        let old = try FileManager.default.attributesOfItem(atPath: rotated.path)
        let handle = try FileHandle(forWritingTo: append)
        try handle.seekToEnd()
        // Repeated cumulative usage must not be counted again after restoring state.
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        let finalEvent = try XCTUnwrap(text.split(separator: "\n").last)
        try handle.write(contentsOf: Data("\n\(finalEvent)\n".utf8))
        try handle.close()
        try data.write(to: rotated, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: try XCTUnwrap(old[.modificationDate])],
                                             ofItemAtPath: rotated.path)
        try FileManager.default.removeItem(at: removed)
        let new = try write("new.jsonl", data)
        let logs = sources([append, rotated, new])
        let relaunched = parser()
        let result = await relaunched.parse(logSources: logs)
        try assertAggregate(result, await parser(persist: false).parse(logSources: logs))
        XCTAssertEqual(result.lifetime.totalTokens, 450)
        let reads = await relaunched.fileReadCountForTesting()
        XCTAssertEqual(reads, 3)
        let third = parser()
        try assertAggregate(await third.parse(logSources: logs), result)
        let thirdReads = await third.fileReadCountForTesting()
        XCTAssertEqual(thirdReads, 0)
    }

    func testInvalidCachesAndChangedCalendarFallBackWithoutLosingTotals() async throws {
        let plain = try write("plain.jsonl", ZstdDecoder.decode(fixture()))
        let logs = sources([plain])
        let expected = await parser().parse(logSources: logs)
        let good = try Data(contentsOf: cacheURL)
        var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: good, format: nil) as? [String: Any])
        plist["version"] = 999
        let wrongVersion = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        plist["version"] = 1
        let legacy = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        for data in [Data("bad".utf8), Data(good.prefix(20)), wrongVersion, legacy] {
            try data.write(to: cacheURL, options: .atomic)
            let relaunched = parser()
            try assertAggregate(await relaunched.parse(logSources: logs), expected)
            let reads = await relaunched.fileReadCountForTesting()
            XCTAssertEqual(reads, 1)
        }
        try good.write(to: cacheURL)
        var changed = calendar!
        changed.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let relaunched = parser(calendar: changed)
        let cold = await parser(persist: false, calendar: changed).parse(logSources: logs)
        try assertAggregate(await relaunched.parse(logSources: logs), cold)
        let reads = await relaunched.fileReadCountForTesting()
        XCTAssertEqual(reads, 1)
    }

    func testCacheNeverStoresConversationText() async throws {
        let marker = "CODEX_PRIVATE_PROMPT_121_NEVER_CACHE"
        let data = try ZstdDecoder.decode(fixture()) + Data("\n{\"prompt\":\"\(marker)\"}\n".utf8)
        let plain = try write("plain.jsonl", data)
        _ = await parser().parse(logSources: sources([plain]))
        let envelope = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: cacheURL), format: nil) as? [String: Any])
        let compressed = try XCTUnwrap(envelope["payload"] as? Data)
        let bytes = try (compressed as NSData).decompressed(using: .lzfse) as Data
        XCTAssertNil(bytes.range(of: Data(marker.utf8)))
        XCTAssertNil(bytes.range(of: Data("last_token_usage".utf8)))
    }

    func testSchemaTwoAllKindHourlyTotalsAreRejectedAndReparsed() async throws {
        reference = Date(timeIntervalSince1970: 1_783_339_200) // 2026-07-06 12:00 UTC
        let plain = try write("schema-two.jsonl", Data((CodexFixtures.twoTokenCountEvents() + "\n").utf8))
        let logs = sources([plain])
        let first = await parser().parse(logSources: logs)
        let hourlyTotals = try XCTUnwrap(first.hourlyTotals)
        XCTAssertEqual(hourlyTotals.values.sorted(), [65, 110])
        var entries = try XCTUnwrap(ParseCacheStore.load([String: CodexJSONLParser.FileCacheEntry].self,
            from: cacheURL, calendar: ParseCacheCalendarIdentity(calendar)))
        let hours = hourlyTotals.keys.sorted()
        // Pre-#91 dev caches counted the 20 and 5 cache-read tokens in these hours.
        entries[plain.path]?.aggregate.hourlyTotals = [hours[0]: 130, hours[1]: 70]
        try ParseCacheStore.save(entries, to: cacheURL, calendar: ParseCacheCalendarIdentity(calendar))
        var envelope = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: cacheURL), format: nil) as? [String: Any])
        envelope["parserSchemaVersion"] = 2
        try PropertyListSerialization.data(fromPropertyList: envelope, format: .binary, options: 0)
            .write(to: cacheURL, options: .atomic)

        let relaunched = parser()
        let result = await relaunched.parse(logSources: logs)
        XCTAssertEqual(result.hourlyTotals, [hours[0]: 110, hours[1]: 65])
        XCTAssertEqual(result.lifetime.totalTokens, 175)
        XCTAssertEqual(result.lifetime.cacheReadTokens, 25)
        let reads = await relaunched.fileReadCountForTesting()
        XCTAssertEqual(reads, 1, "Schema 2 must force a full parse even when the log fingerprint is unchanged.")
    }

    func testDifferentParserSchemaForcesFullParseWithCorrectTotals() async throws {
        try await assertRejectedParserSchema(-1)
    }

    func testLegacyCacheWithoutParserSchemaForcesFullParseWithCorrectTotals() async throws {
        try await assertRejectedParserSchema(nil)
    }

    private func assertRejectedParserSchema(_ schema: Int?) async throws {
        let data = try fixture()
        let plain = try write("schema.jsonl", ZstdDecoder.decode(data))
        let compressed = try write("compressed-schema.jsonl.zst", data)
        let logs = sources([plain, compressed])
        _ = await parser().parse(logSources: logs)
        var envelope = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: cacheURL), format: nil) as? [String: Any])
        let payload = try XCTUnwrap(envelope["payload"] as? Data)
        var entries = try PropertyListDecoder().decode([String: CodexJSONLParser.FileCacheEntry].self,
                                                      from: (payload as NSData).decompressed(using: .lzfse) as Data)
        // Keep the real fingerprint but simulate obsolete parser output, with a valid digest.
        for log in logs { entries[log.url.path]?.aggregate = .empty }
        let staleRaw = try PropertyListEncoder().encode(entries)
        let stalePayload = try (staleRaw as NSData).compressed(using: .lzfse) as Data
        envelope["rawSize"] = staleRaw.count
        envelope["payload"] = stalePayload
        envelope["digest"] = Data(SHA256.hash(data: stalePayload))
        // Every other envelope check must pass, so this test isolates the schema guard.
        try PropertyListSerialization.data(fromPropertyList: envelope, format: .binary, options: 0)
            .write(to: cacheURL, options: .atomic)
        XCTAssertNotNil(ParseCacheStore.load([String: CodexJSONLParser.FileCacheEntry].self,
            from: cacheURL, calendar: ParseCacheCalendarIdentity(calendar)))
        envelope["parserSchemaVersion"] = schema
        try PropertyListSerialization.data(fromPropertyList: envelope, format: .binary, options: 0)
            .write(to: cacheURL, options: .atomic)

        try await forgetCompressedFixture(compressed)
        let relaunched = parser()
        let result = await relaunched.parse(logSources: logs)
        XCTAssertEqual(result.lifetime.totalTokens, 300)
        try assertAggregate(result, await parser(persist: false).parse(logSources: logs))
        let reads = await relaunched.fileReadCountForTesting()
        XCTAssertEqual(reads, 2)
    }
}

extension CodexPersistentCacheTests {
    func testStreamedCompressedAggregatesMatchPlainFixturesAcrossCalendarsAndSessions() async throws {
        let contexts = #"{"type":"turn_context","payload":{"model":"gpt-5.5","service_tier":"fast"}}"#
        let synthetic = Data(([contexts] + CodexFixtures.d5CumulativeSequence()
            + [CodexFixtures.twoTokenCountEvents(), CodexFixtures.creditsAndResetBank()])
            .joined(separator: "\n").appending("\n").utf8)
        for (index, data) in [try fixture(), rawZstd(synthetic)].enumerated() {
            let compressed = try write("aggregate-\(index).jsonl.zst", data)
            let plain = try write("reference-\(index).jsonl", ZstdDecoder.decode(data))
            for zone in ["UTC", "Asia/Kathmandu", "America/Los_Angeles"] {
                var calendar = self.calendar!
                calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
                for session in ["first-session", "other-account-session"] {
                    let now = reference!
                    let expected = await CodexJSONLParser(calendar: calendar, now: { now }).parse(logSources: [
                        LogSource(providerID: .codex, url: plain, sessionID: session)
                    ])
                    let actual = await CodexJSONLParser(calendar: calendar, now: { now }).parse(logSources: [
                        LogSource(providerID: .codex, url: compressed, sessionID: session)
                    ])
                    try assertAggregate(actual, expected)
                    XCTAssertEqual(actual.dailyReportedTotals, expected.dailyReportedTotals)
                }
            }
        }
    }

    /// A single raw Zstandard block keeps the comparison fixture independent of
    /// any encoder dependency and exercises the real streaming decoder.
    private func rawZstd(_ bytes: Data) -> Data {
        precondition(bytes.count < 128 * 1024)
        var frame = Data([0x28, 0xb5, 0x2f, 0xfd, 0xa0])
        for shift in 0..<4 { frame.append(UInt8(truncatingIfNeeded: bytes.count >> (shift * 8))) }
        let block = (bytes.count << 3) | 1
        for shift in 0..<3 { frame.append(UInt8(truncatingIfNeeded: block >> (shift * 8))) }
        return frame + bytes
    }

}
