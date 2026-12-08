import CryptoKit
import os
import XCTest
@testable import AIUsageDashboardCore

final class ClaudePersistentCacheTests: XCTestCase {
    private var root: URL!
    private var calendar: Calendar!
    private let reference = Date(timeIntervalSince1970: 1_788_777_600) // 2026-09-07 UTC

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        calendar.locale = Locale(identifier: "en_US_POSIX")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testRetainedRecordsKeepOnlyUsageFieldsAcrossAppendAndRelaunch() async throws {
        let text = "{\"type\":\"assistant\",\"timestamp\":\"2026-09-07T00:30:00Z\","
            + "\"requestId\":\"redundant-request\",\"sessionId\":\"redundant-session\",\"uuid\":\"redundant-uuid\","
            + "\"message\":{\"id\":\"chosen-key\",\"model\":\"claude-sonnet-4-5\","
            + "\"usage\":{\"input_tokens\":10,\"output_tokens\":20}}}\n"
        let url = try write("compact", text)
        let instance = parser()
        let original = await instance.parse(logSources: try sources([url]))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        let correction = text.replacingOccurrences(of: "output_tokens\":20", with: "output_tokens\":40")
        try handle.write(contentsOf: Data(correction.utf8))
        try handle.close()
        let appended = await instance.parse(logSources: try sources([url]))
        XCTAssertEqual(original.lifetime.totalTokens, 30)
        XCTAssertEqual(appended.lifetime.totalTokens, 50)
        for parser in [instance, self.parser()] {
            _ = await parser.parse(logSources: try sources([url]))
            let entries = await parser.fileCache
            let record = try XCTUnwrap(entries[url.path]?.recordsByID["chosen-key"])
            func stride<Value>(of value: Value) -> Int { MemoryLayout<Value>.stride }
            XCTAssertLessThanOrEqual(stride(of: record), 120,
                                     "A retained message needs usage/buckets/model, not four identity strings.")
            let fields = Set(Mirror(reflecting: record).children.compactMap(\.label))
            XCTAssertTrue(fields.isDisjoint(with: ["messageID", "requestID", "sessionID", "uuid"]),
                          "The dictionary already owns the chosen identity; other IDs are never read again.")
            let bytes = try JSONEncoder().encode(record)
            for redundant in ["redundant-request", "redundant-session", "redundant-uuid", "chosen-key"] {
                XCTAssertNil(bytes.range(of: Data(redundant.utf8)))
            }
        }
    }

    func testRelaunchReusesEveryUnchangedFileWithoutReadingLogs() async throws {
        let urls = try [write("a", line("shared", 10)),
                        write("b", line("shared", 20) + line("unique", 30))]
        let first = await parser().parse(logSources: try sources(urls))
        let relaunched = parser()
        let second = await relaunched.parse(logSources: try sources(urls))
        assertAggregate(second, first)
        XCTAssertEqual(second.lifetime.allTokensIncludingCacheReads, 80)
        XCTAssertEqual(second.lifetime.totalTokens, 70)
        XCTAssertEqual(second.lifetime.cacheReadTokens, 10)
        let stats = await relaunched.lastParseStats
        XCTAssertEqual(stats.hits, 2)
        XCTAssertEqual(stats.fullParses, 0)
        XCTAssertEqual(stats.bytesRead, 0)
    }

    func testRelaunchAppendsAddsPrunesAndRejectsRotatedFile() async throws {
        let append = try write("append", line("shared", 10))
        let stable = try write("stable", line("stable", 20, timestamp: "2026-08-06T01:00:00Z"))
        let deleted = try write("deleted", line("deleted", 900))
        let rotated = try write("rotated", line("rotated", 100))
        let oldSources = try sources([append, stable, deleted, rotated])
        _ = await parser().parse(logSources: oldSources)
        let handle = try FileHandle(forWritingTo: append)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line("shared", 40, model: "claude-opus-4-5").utf8))
        try handle.close()
        try FileManager.default.removeItem(at: deleted)
        // Identical size and mtime; only the file ID proves this was replaced.
        try Data(line("rotated", 200).utf8).write(to: rotated, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: try XCTUnwrap(oldSources[3].lastModified)],
                                             ofItemAtPath: rotated.path)
        let newFile = try write("new", line("new", 30, timestamp: "2026-09-06T23:00:00Z"))
        let current = try sources([append, stable, rotated, newFile])
        XCTAssertEqual(current[2].fileSize, oldSources[3].fileSize)
        XCTAssertNotEqual(current[2].fileIdentifier, oldSources[3].fileIdentifier)
        let relaunched = parser()
        let result = await relaunched.parse(logSources: current)
        let cold = await parser(persist: false).parse(logSources: current)
        assertAggregate(result, cold)
        XCTAssertEqual(result.lifetime.allTokensIncludingCacheReads, 350)
        XCTAssertEqual(result.lifetime.totalTokens, 330)
        XCTAssertEqual(result.lifetime.cacheReadTokens, 20)
        XCTAssertEqual(result.today.allTokensIncludingCacheReads, 270)
        XCTAssertEqual(result.today.totalTokens, 260)
        XCTAssertEqual(result.today.cacheReadTokens, 10)
        let stats = await relaunched.lastParseStats
        XCTAssertEqual(stats.hits, 1)
        XCTAssertEqual(stats.appends, 1)
        XCTAssertEqual(stats.fullParses, 2)
        let entries = await relaunched.fileCache
        XCTAssertNil(entries[deleted.path])
        let third = parser()
        assertAggregate(await third.parse(logSources: current), cold)
        let thirdStats = await third.lastParseStats
        XCTAssertEqual(thirdStats.hits, 4)
        XCTAssertEqual(thirdStats.fullParses, 0)
    }

    func testCorruptTruncatedAndWrongVersionCachesFallBack() async throws {
        let url = try write("a", line("a", 10))
        let logs = try sources([url])
        let expected = await parser().parse(logSources: logs)
        let good = try Data(contentsOf: cacheURL)
        var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: good, format: nil) as? [String: Any])
        plist["version"] = 999
        let wrongVersion = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        plist["version"] = 1
        let legacy = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        plist["version"] = 2
        var payload = try XCTUnwrap(plist["payload"] as? Data)
        payload[payload.count / 2] ^= 1
        plist["payload"] = payload
        let corruptPayload = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        for data in [Data("corrupt".utf8), Data(good.prefix(good.count / 2)), wrongVersion, legacy, corruptPayload] {
            try data.write(to: cacheURL, options: .atomic)
            let relaunched = parser()
            assertAggregate(await relaunched.parse(logSources: logs), expected)
            let stats = await relaunched.lastParseStats
            XCTAssertEqual(stats.fullParses, 1)
            XCTAssertEqual(stats.hits, 0)
        }
    }

    func testCalendarTimeZoneLocaleAndWeekRulesInvalidateDiskCache() async throws {
        let url = try write("a", line("a", 10, timestamp: "2026-09-07T00:30:00Z"))
        let logs = try sources([url])
        _ = await parser().parse(logSources: logs)
        let good = try Data(contentsOf: cacheURL)
        var changedZone = calendar!
        changedZone.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        var changedLocale = calendar!
        changedLocale.locale = Locale(identifier: "fr_FR")
        var changedWeek = calendar!
        changedWeek.firstWeekday = calendar.firstWeekday == 1 ? 2 : 1
        var changedMinimum = calendar!
        changedMinimum.minimumDaysInFirstWeek = calendar.minimumDaysInFirstWeek == 1 ? 4 : 1
        var changedIdentifier = Calendar(identifier: .buddhist)
        changedIdentifier.timeZone = calendar.timeZone
        for changed in [changedZone, changedLocale, changedWeek, changedMinimum, changedIdentifier] {
            try good.write(to: cacheURL, options: .atomic)
            let relaunched = parser(calendar: changed)
            let cold = await parser(persist: false, calendar: changed).parse(logSources: logs)
            assertAggregate(await relaunched.parse(logSources: logs), cold)
            let stats = await relaunched.lastParseStats
            XCTAssertEqual(stats.fullParses, 1)
            XCTAssertEqual(stats.hits, 0)
        }
    }

    func testSchemaTwoUnkeyedAllKindHourlyTotalsAreRejectedAndReparsed() async throws {
        let text = "{\"type\":\"assistant\",\"timestamp\":\"2026-09-07T00:30:00Z\","
            + "\"message\":{\"model\":\"claude-sonnet-4-5\",\"usage\":{\"input_tokens\":13,"
            + "\"output_tokens\":17,\"cache_read_input_tokens\":23}}}\n"
        let url = try write("schema-two-unkeyed", text)
        let logs = try sources([url])
        let first = await parser().parse(logSources: logs)
        let hour = try XCTUnwrap(try XCTUnwrap(first.hourlyTotals).keys.first)
        XCTAssertEqual(first.hourlyTotals, [hour: 30])
        var entries = try XCTUnwrap(ParseCacheStore.load([String: ClaudeJSONLParser.FileCacheEntry].self,
            from: cacheURL, calendar: ParseCacheCalendarIdentity(calendar)))
        XCTAssertTrue(try XCTUnwrap(entries[url.path]).recordsByID.isEmpty)
        // Unkeyed records persist their hour bucket, unlike keyed records rebuilt on merge.
        entries[url.path]?.unkeyedAggregate.hourlyTotals = [hour: 53]
        try ParseCacheStore.save(entries, to: cacheURL, calendar: ParseCacheCalendarIdentity(calendar))
        var envelope = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: cacheURL), format: nil) as? [String: Any])
        envelope["parserSchemaVersion"] = 2
        try PropertyListSerialization.data(fromPropertyList: envelope, format: .binary, options: 0)
            .write(to: cacheURL, options: .atomic)

        let relaunched = parser()
        let result = await relaunched.parse(logSources: logs)
        XCTAssertEqual(result.hourlyTotals, [hour: 30])
        XCTAssertEqual(result.lifetime.totalTokens, 30)
        XCTAssertEqual(result.lifetime.cacheReadTokens, 23)
        let stats = await relaunched.lastParseStats
        XCTAssertEqual(stats.fullParses, 1)
        XCTAssertEqual(stats.hits, 0)
        XCTAssertGreaterThan(stats.bytesRead, 0)
    }

    func testDifferentParserSchemaForcesFullParseWithCorrectTotals() async throws {
        try await assertRejectedParserSchema(-1)
    }

    func testLegacyCacheWithoutParserSchemaForcesFullParseWithCorrectTotals() async throws {
        try await assertRejectedParserSchema(nil)
    }

    func testDiskCacheContainsNoPromptOrRawContinuityTail() async throws {
        let marker = "DISTINCTIVE_PRIVATE_PROMPT_121_DO_NOT_PERSIST"
        let url = try write("a", line("a", 10) + "{\"type\":\"user\",\"message\":\"\(marker)\"}\n")
        let instance = parser()
        _ = await instance.parse(logSources: try sources([url]))
        let envelope = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: cacheURL), format: nil) as? [String: Any])
        let compressed = try XCTUnwrap(envelope["payload"] as? Data)
        let bytes = try (compressed as NSData).decompressed(using: .lzfse) as Data
        XCTAssertNil(bytes.range(of: Data(marker.utf8)))
        XCTAssertNil(bytes.range(of: Data("\"type\":\"assistant\"".utf8)))
        let entries = await instance.fileCache
        // The append guard must persist a digest, never the final raw log bytes.
        XCTAssertEqual(entries[url.path]?.continuityTail.count, 32)
        let relaunched = parser()
        _ = await relaunched.parse(logSources: try sources([url]))
        let stats = await relaunched.lastParseStats
        XCTAssertEqual(stats.hits, 1)
    }

    func testReadFailureDoesNotReplaceLastSuccessfulDiskCache() async throws {
        let url = try write("a", line("a", 10))
        let logs = try sources([url])
        let instance = parser()
        _ = await instance.parse(logSources: logs)
        let good = try Data(contentsOf: cacheURL)
        try FileManager.default.removeItem(at: url)
        let failed = await instance.parse(logSources: [.init(providerID: .claudeCode, url: url)])
        XCTAssertFalse(failed.warnings.isEmpty)
        XCTAssertEqual(try Data(contentsOf: cacheURL), good)
    }

    func testFrequentChangesCheckpointOnceThenCatchUpSafelyOnRelaunch() async throws {
        let clock = OSAllocatedUnfairLock(initialState: reference)
        let instance = ClaudeJSONLParser(calendar: calendar, now: { clock.withLock { $0 } }, cacheURL: cacheURL)
        let url = try write("a", line("a", 10))
        _ = await instance.parse(logSources: try sources([url]))
        let checkpoint = try Data(contentsOf: cacheURL)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line("b", 20).utf8))
        try handle.close()
        let updated = await instance.parse(logSources: try sources([url]))
        XCTAssertEqual(updated.lifetime.allTokensIncludingCacheReads, 60)
        XCTAssertEqual(updated.lifetime.totalTokens, 50)
        XCTAssertEqual(updated.lifetime.cacheReadTokens, 10)
        XCTAssertEqual(try Data(contentsOf: cacheURL), checkpoint,
                       "a watcher refresh must not rewrite the entire cache every few seconds")
        let relaunched = parser()
        assertAggregate(await relaunched.parse(logSources: try sources([url])), updated)
        let stats = await relaunched.lastParseStats
        XCTAssertEqual(stats.appends, 1)
        XCTAssertEqual(stats.fullParses, 0)
        // Simulate a long-lived process reaching the next successful checkpoint.
        try checkpoint.write(to: cacheURL, options: .atomic)
        clock.withLock { $0 = $0.addingTimeInterval(300) }
        _ = await instance.parse(logSources: try sources([url]))
        let checkpointed = parser()
        assertAggregate(await checkpointed.parse(logSources: try sources([url])), updated)
        let checkpointStats = await checkpointed.lastParseStats
        XCTAssertEqual(checkpointStats.hits, 1)
        XCTAssertEqual(checkpointStats.appends, 0)
    }

    func testUnwritableCacheDoesNotLoseSuccessfulUsage() async throws {
        let blocked = root.appendingPathComponent("not-a-directory")
        try Data("fixture".utf8).write(to: blocked)
        let now = reference
        let instance = ClaudeJSONLParser(calendar: calendar, now: { now },
                                         cacheURL: blocked.appendingPathComponent("cache.plist"))
        let url = try write("a", line("a", 10))
        let result = await instance.parse(logSources: try sources([url]))
        XCTAssertEqual(result.lifetime.allTokensIncludingCacheReads, 25)
        XCTAssertEqual(result.lifetime.totalTokens, 20)
        XCTAssertEqual(result.lifetime.cacheReadTokens, 5)
        XCTAssertTrue(result.warnings.isEmpty)
    }

    func testRemovedFilesArePrunedFromDiskBeforeTheNextCheckpoint() async throws {
        let instance = parser()
        let url = try write("removed", line("a", 10))
        _ = await instance.parse(logSources: try sources([url]))
        try FileManager.default.removeItem(at: url)
        _ = await instance.parse(logSources: [])
        let data = try Data(contentsOf: cacheURL)
        let envelope = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil)
            as? [String: Any])
        let payload = try XCTUnwrap(envelope["payload"] as? Data)
        let entries = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: (payload as NSData).decompressed(using: .lzfse) as Data, format: nil)
            as? [String: Any])
        XCTAssertTrue(entries.isEmpty)
    }

    func testRelaunchResumesAnIncompleteRecordWithoutCachingItsText() async throws {
        let complete = line("b", 20)
        let split = complete.index(complete.startIndex, offsetBy: complete.count / 2)
        let url = try write("a", line("a", 10) + complete[..<split])
        _ = await parser().parse(logSources: try sources([url]))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(complete[split...].utf8))
        try handle.close()
        let relaunched = parser()
        let result = await relaunched.parse(logSources: try sources([url]))
        XCTAssertEqual(result.lifetime.allTokensIncludingCacheReads, 60)
        XCTAssertEqual(result.lifetime.totalTokens, 50)
        XCTAssertEqual(result.lifetime.cacheReadTokens, 10)
        assertAggregate(result, await parser(persist: false).parse(logSources: try sources([url])))
        let stats = await relaunched.lastParseStats
        XCTAssertEqual(stats.appends, 1)
        XCTAssertEqual(stats.fullParses, 0)
    }
}

private extension ClaudePersistentCacheTests {
    var cacheURL: URL { root.appendingPathComponent("cache/claude.plist") }

    func assertRejectedParserSchema(_ schema: Int?) async throws {
        let url = try write("schema", line("schema", 10))
        let logs = try sources([url])
        _ = await parser().parse(logSources: logs)
        var envelope = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: cacheURL), format: nil) as? [String: Any])
        let payload = try XCTUnwrap(envelope["payload"] as? Data)
        var entries = try PropertyListDecoder().decode([String: ClaudeJSONLParser.FileCacheEntry].self,
                                                      from: (payload as NSData).decompressed(using: .lzfse) as Data)
        // Keep the real fingerprint but simulate obsolete parser output, with a valid digest.
        entries[url.path]?.recordsByID = [:]
        entries[url.path]?.unkeyedAggregate = .empty
        let stalePayload = try (PropertyListEncoder().encode(entries) as NSData).compressed(using: .lzfse) as Data
        envelope["payload"] = stalePayload
        envelope["digest"] = Data(SHA256.hash(data: stalePayload))
        envelope["parserSchemaVersion"] = schema
        try PropertyListSerialization.data(fromPropertyList: envelope, format: .binary, options: 0)
            .write(to: cacheURL, options: .atomic)

        let relaunched = parser()
        let result = await relaunched.parse(logSources: logs)
        XCTAssertEqual(result.lifetime.allTokensIncludingCacheReads, 25)
        XCTAssertEqual(result.lifetime.totalTokens, 20)
        XCTAssertEqual(result.lifetime.cacheReadTokens, 5)
        assertAggregate(result, await parser(persist: false).parse(logSources: logs))
        let stats = await relaunched.lastParseStats
        XCTAssertEqual(stats.fullParses, 1)
        XCTAssertEqual(stats.hits, 0)
        XCTAssertEqual(stats.appends, 0)
    }

    func parser(persist: Bool = true, calendar: Calendar? = nil) -> ClaudeJSONLParser {
        let now = reference
        return ClaudeJSONLParser(calendar: calendar ?? self.calendar, now: { now },
                                 cacheURL: persist ? cacheURL : nil)
    }

    func line(_ id: String, _ output: Int, timestamp: String = "2026-09-07T10:00:00Z",
              model: String = "claude-sonnet-4-5") -> String {
        "{\"type\":\"assistant\",\"timestamp\":\"\(timestamp)\","
            + "\"message\":{\"id\":\"\(id)\",\"model\":\"\(model)\","
            + "\"usage\":{\"input_tokens\":3,\"output_tokens\":\(output),\"cache_read_input_tokens\":5,"
            + "\"cache_creation_input_tokens\":7,\"cache_creation\":{\"ephemeral_1h_input_tokens\":2}}}}\n"
    }

    func write(_ name: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(name + ".jsonl")
        try Data(text.utf8).write(to: url)
        return url
    }

    func sources(_ urls: [URL]) throws -> [LogSource] {
        try urls.map { url in
            let fresh = URL(fileURLWithPath: url.path)
            let values = try fresh.resourceValues(forKeys: [
                .contentModificationDateKey, .fileSizeKey, .fileResourceIdentifierKey
            ])
            return LogSource(providerID: .claudeCode, url: fresh,
                             lastModified: values.contentModificationDate,
                             fileSize: values.fileSize.map(UInt64.init),
                             fileIdentifier: values.fileResourceIdentifier as? Data)
        }
    }

    func assertUsage(_ actual: TokenUsage, _ expected: TokenUsage,
                     file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.inputTokens, expected.inputTokens, file: file, line: line)
        XCTAssertEqual(actual.outputTokens, expected.outputTokens, file: file, line: line)
        XCTAssertEqual(actual.cacheReadTokens, expected.cacheReadTokens, file: file, line: line)
        XCTAssertEqual(actual.cacheCreationTokens, expected.cacheCreationTokens, file: file, line: line)
        XCTAssertEqual(actual.cacheCreation1hTokens, expected.cacheCreation1hTokens, file: file, line: line)
        XCTAssertEqual(actual.reasoningTokens, expected.reasoningTokens, file: file, line: line)
        XCTAssertEqual(actual.confidence, expected.confidence, file: file, line: line)
        XCTAssertEqual(actual.totalTokens, expected.totalTokens, file: file, line: line)
    }

    func assertAggregate(_ actual: ClaudeJSONLParser.AggregateUsage,
                         _ expected: ClaudeJSONLParser.AggregateUsage,
                         file: StaticString = #filePath, line: UInt = #line) {
        assertUsage(actual.today, expected.today, file: file, line: line)
        assertUsage(actual.week, expected.week, file: file, line: line)
        assertUsage(actual.month, expected.month, file: file, line: line)
        assertUsage(actual.lifetime, expected.lifetime, file: file, line: line)
        XCTAssertEqual(actual.dailyTotals, expected.dailyTotals, file: file, line: line)
        XCTAssertEqual(actual.hourlyTotals, expected.hourlyTotals, file: file, line: line)
        XCTAssertEqual(Set(actual.dailyModelUsage.keys), Set(expected.dailyModelUsage.keys),
                       file: file, line: line)
        for (day, models) in expected.dailyModelUsage {
            XCTAssertEqual(Set(actual.dailyModelUsage[day, default: [:]].keys), Set(models.keys),
                           file: file, line: line)
            for (model, usage) in models {
                guard let actualUsage = actual.dailyModelUsage[day]?[model] else { continue }
                assertUsage(actualUsage, usage, file: file, line: line)
            }
        }
        XCTAssertEqual(actual.warnings.map(\.message), expected.warnings.map(\.message), file: file, line: line)
    }
}
