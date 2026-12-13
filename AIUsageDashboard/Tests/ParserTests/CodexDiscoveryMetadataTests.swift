import XCTest
@testable import AIUsageDashboardCore

final class CodexDiscoveryMetadataTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        tempDirectory = tempDirectory.resolvingSymlinksInPath().standardizedFileURL
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: tempDirectory)
    }

    private func codexDirectory() -> URL { tempDirectory.appendingPathComponent(".codex") }

    @discardableResult
    private func writeSession(_ name: String, to codex: URL, events: [String]) throws -> URL {
        let sessions = codex.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let file = sessions.appendingPathComponent(name)
        try Data(events.joined(separator: "\n").utf8).write(to: file, options: .atomic)
        return file
    }

    private func makeParser(cacheURL: URL? = nil) -> CodexJSONLParser {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return CodexJSONLParser(calendar: calendar, now: { Date(timeIntervalSince1970: 1_783_339_200) },
                                cacheURL: cacheURL)
    }

    private func components(_ usage: TokenUsage) -> [Int?] {
        [usage.inputTokens, usage.outputTokens, usage.cacheReadTokens, usage.cacheCreationTokens,
         usage.cacheCreation1hTokens, usage.reasoningTokens, usage.totalTokens]
    }

    func testUnchangedDiscoverySkipsMetadataReadsAndPreservesTotalsAfterRelaunch() async throws {
        let codex = codexDirectory()
        for index in 0..<3 {
            try writeSession("rollout-\(index).jsonl", to: codex, events: [CodexFixtures.twoTokenCountEvents()])
        }
        let cache = tempDirectory.appendingPathComponent("parse-cache.plist")
        let parser = makeParser(cacheURL: cache)
        let provider = CodexProvider(parser: parser, codexDirectory: codex, environment: [:])
        let first = await parser.parse(logSources: try await provider.discoverLogSources())
        let firstMetadataReads = await parser.metadataReadCountForTesting()
        XCTAssertEqual(firstMetadataReads, 3)
        let logs = try await provider.discoverLogSources()
        XCTAssertEqual(logs.count, 3)
        for log in logs {
            XCTAssertNotNil(log.fileSize)
            XCTAssertNotNil(log.fileIdentifier)
        }
        let second = await parser.parse(logSources: logs)
        let secondMetadataReads = await parser.metadataReadCountForTesting()
        XCTAssertEqual(secondMetadataReads, firstMetadataReads)
        XCTAssertEqual(second.lifetime.totalTokens, 525)
        XCTAssertEqual(second.today.totalTokens, 525)
        XCTAssertEqual(components(second.lifetime), components(first.lifetime))
        XCTAssertEqual(second.dailyTotals, first.dailyTotals)
        XCTAssertEqual(second.hourlyTotals, first.hourlyTotals)
        XCTAssertEqual(second.finalReportedTotalTokens, first.finalReportedTotalTokens)
        let relaunched = makeParser(cacheURL: cache)
        let third = await relaunched.parse(logSources: try await provider.discoverLogSources())
        let relaunchMetadataReads = await relaunched.metadataReadCountForTesting()
        let relaunchFileReads = await relaunched.fileReadCountForTesting()
        XCTAssertEqual(components(third.lifetime), components(first.lifetime))
        XCTAssertEqual(relaunchMetadataReads, 0)
        XCTAssertEqual(relaunchFileReads, 0)
    }

    func testSchemaFourCacheBackfillsDiscoveryIdentityWithoutReparsing() async throws {
        let codex = codexDirectory()
        for index in 0..<3 {
            try writeSession("rollout-\(index).jsonl", to: codex, events: [CodexFixtures.twoTokenCountEvents()])
        }
        let seed = makeParser()
        let provider = CodexProvider(parser: seed, codexDirectory: codex, environment: [:])
        let expected = await seed.parse(logSources: try await provider.discoverLogSources())
        let seedEntries = await seed.fileCache
        let encoded = try PropertyListEncoder().encode(seedEntries)
        var legacy = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: encoded, format: nil) as? [String: [String: Any]])
        for path in Array(legacy.keys) {
            legacy[path]?.removeValue(forKey: "discoveryIdentifier")
        }
        let legacyData = try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0)
        let entries = try PropertyListDecoder().decode([String: CodexJSONLParser.FileCacheEntry].self,
                                                       from: legacyData)
        XCTAssertEqual(entries.count, 3)
        XCTAssertTrue(entries.values.allSatisfy { $0.discoveryIdentifier == nil })
        let cache = tempDirectory.appendingPathComponent("schema-four.plist")
        let calendar = await seed.calendar
        XCTAssertEqual(ParseCacheStore.parserSchemaVersion, 4, "Discovery metadata must not invalidate usage caches.")
        try ParseCacheStore.save(entries, to: cache, calendar: ParseCacheCalendarIdentity(calendar))
        let parser = makeParser(cacheURL: cache)
        let first = await parser.parse(logSources: try await provider.discoverLogSources())
        let firstMetadataReads = await parser.metadataReadCountForTesting()
        let firstFileReads = await parser.fileReadCountForTesting()
        XCTAssertEqual(firstMetadataReads, 3)
        XCTAssertEqual(firstFileReads, 0, "Legacy usage must be reused, not reparsed.")
        let second = await parser.parse(logSources: try await provider.discoverLogSources())
        let secondMetadataReads = await parser.metadataReadCountForTesting()
        XCTAssertEqual(secondMetadataReads, firstMetadataReads, "Backfilled entries must use the fast path.")
        let relaunched = makeParser(cacheURL: cache)
        let third = await relaunched.parse(logSources: try await provider.discoverLogSources())
        let relaunchMetadataReads = await relaunched.metadataReadCountForTesting()
        let relaunchFileReads = await relaunched.fileReadCountForTesting()
        XCTAssertEqual(relaunchMetadataReads, 0, "Backfilled identities must be persisted.")
        XCTAssertEqual(relaunchFileReads, 0)
        for result in [first, second, third] {
            XCTAssertEqual(result.lifetime.totalTokens, 525)
            XCTAssertEqual(components(result.lifetime), components(expected.lifetime))
            XCTAssertEqual(result.dailyTotals, expected.dailyTotals)
            XCTAssertEqual(result.hourlyTotals, expected.hourlyTotals)
            XCTAssertEqual(result.finalReportedTotalTokens, expected.finalReportedTotalTokens)
        }
    }

    func testDiscoveryObservesAppendCreateDeleteAndEqualFingerprintRotation() async throws {
        let codex = codexDirectory()
        let data = CodexFixtures.twoTokenCountEvents() + "\n"
        let appended = try writeSession("append.jsonl", to: codex, events: [data])
        let rotated = try writeSession("rotate.jsonl", to: codex, events: [data])
        let deleted = try writeSession("delete.jsonl", to: codex, events: [data])
        let parser = makeParser()
        let provider = CodexProvider(parser: parser, codexDirectory: codex, environment: [:])
        let oldLogs = try await provider.discoverLogSources()
        _ = await parser.parse(logSources: oldLogs)
        let old = try XCTUnwrap(oldLogs.first { $0.url == rotated })
        let handle = try FileHandle(forWritingTo: appended)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(data.utf8))
        try handle.close()
        // Change usage without changing byte length, then preserve the old date.
        let replacement = data.replacingOccurrences(of: "100", with: "200")
        XCTAssertNotEqual(replacement, data)
        XCTAssertEqual(replacement.utf8.count, data.utf8.count)
        try Data(replacement.utf8).write(to: rotated, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: try XCTUnwrap(old.lastModified)],
                                             ofItemAtPath: rotated.path)
        try FileManager.default.removeItem(at: deleted)
        try writeSession("new.jsonl", to: codex, events: [data])
        let logs = try await provider.discoverLogSources()
        let changed = try XCTUnwrap(logs.first { $0.url == rotated })
        XCTAssertEqual(changed.fileSize, old.fileSize)
        XCTAssertEqual(changed.lastModified, old.lastModified)
        XCTAssertNotEqual(changed.fileIdentifier, old.fileIdentifier)
        let result = await parser.parse(logSources: logs)
        let cold = await makeParser().parse(logSources: logs)
        XCTAssertEqual(components(result.lifetime), components(cold.lifetime))
        XCTAssertEqual(result.lifetime.totalTokens, 800)
        XCTAssertEqual(result.dailyTotals, cold.dailyTotals)
        XCTAssertEqual(result.finalReportedTotalTokens, cold.finalReportedTotalTokens)
        let reads = await parser.fileReadCountForTesting()
        let metadataReads = await parser.metadataReadCountForTesting()
        XCTAssertEqual(reads, 6, "Append, replacement and new file must each be read.")
        XCTAssertEqual(metadataReads, 6)
        let warm = await parser.parse(logSources: try await provider.discoverLogSources())
        let warmMetadataReads = await parser.metadataReadCountForTesting()
        XCTAssertEqual(components(warm.lifetime), components(result.lifetime))
        XCTAssertEqual(warmMetadataReads, metadataReads)
        XCTAssertFalse(result.files.contains { $0.path == deleted.path })
    }

    func testCompressedLogsKeepReadingTheirOwnMetadata() async throws {
        let codex = codexDirectory()
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "usage.jsonl", withExtension: "zst"))
        let sessions = codex.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let compressed = sessions.appendingPathComponent("rollout.jsonl.zst")
        try Data(contentsOf: fixture).write(to: compressed)
        let parser = makeParser()
        let provider = CodexProvider(parser: parser, codexDirectory: codex, environment: [:])
        let discovered = try await provider.discoverLogSources()
        let source = try XCTUnwrap(discovered.first)
        let first = await parser.parse(logSources: discovered)
        let misleading = LogSource(providerID: .codex, url: source.url, sessionID: source.sessionID,
                                   lastModified: .distantFuture, fileSize: source.fileSize,
                                   fileIdentifier: source.fileIdentifier)
        let second = await parser.parse(logSources: [misleading])
        XCTAssertEqual(components(second.lifetime), components(first.lifetime))
        let metadataReads = await parser.metadataReadCountForTesting()
        let fileReads = await parser.fileReadCountForTesting()
        XCTAssertEqual(metadataReads, 2)
        XCTAssertLessThanOrEqual(fileReads, 1, "The process-wide compressed cache may already contain this fixture.")
    }

    func testMissingDiscoveryFieldsUseMetadataFallback() async throws {
        let codex = codexDirectory()
        try writeSession("rollout.jsonl", to: codex, events: [CodexFixtures.twoTokenCountEvents()])
        let parser = makeParser()
        let provider = CodexProvider(parser: parser, codexDirectory: codex, environment: [:])
        let discovered = try await provider.discoverLogSources()
        let source = try XCTUnwrap(discovered.first)
        let first = await parser.parse(logSources: [source])
        let incomplete = [
            LogSource(providerID: .codex, url: source.url, lastModified: source.lastModified,
                      fileSize: source.fileSize),
            LogSource(providerID: .codex, url: source.url, lastModified: source.lastModified,
                      fileIdentifier: source.fileIdentifier),
            LogSource(providerID: .codex, url: source.url, fileSize: source.fileSize,
                      fileIdentifier: source.fileIdentifier)
        ]
        for log in incomplete {
            let result = await parser.parse(logSources: [log])
            XCTAssertEqual(components(result.lifetime), components(first.lifetime))
        }
        let reads = await parser.metadataReadCountForTesting()
        XCTAssertEqual(reads, 4)
    }
}
