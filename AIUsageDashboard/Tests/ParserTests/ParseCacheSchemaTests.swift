import CryptoKit
import XCTest
@testable import AIUsageDashboardCore

final class ParseCacheSchemaTests: XCTestCase {
    private var root: URL!
    private var calendar: Calendar!
    private let reference = Date(timeIntervalSince1970: 1_783_339_200) // 2026-07-06 12:00 UTC

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testPersistedParserOutputMatchesSchemaGolden() async throws {
        let claude = try await claudeEntries()
        let codex = try await codexEntries()
        let snapshot: [String: Any] = [
            "claude": try normalizedEntries(claude),
            "codex": try normalizedEntries(codex)
        ]
        let hash = SHA256.hash(data: try canonicalData(snapshot)).map { String(format: "%02x", $0) }.joined()
        // Pair the output with its schema; a parser change must invalidate installed caches.
        let goldenBySchema = [
            2: "f122a1a510f75927b273d477cd2baaffdc336383a9515893e6a426c01c82ad16",
            3: "90ba2b23ff90b775f5b9a62ada675f5b5f950d558ba4c83088c930b9fe86cb16",
            4: "90ba2b23ff90b775f5b9a62ada675f5b5f950d558ba4c83088c930b9fe86cb16",
            5: "90ba2b23ff90b775f5b9a62ada675f5b5f950d558ba4c83088c930b9fe86cb16"
        ]
        XCTAssertEqual(hash, goldenBySchema[ParseCacheStore.parserSchemaVersion],
                       "Parser output changed. Bump ParseCacheStore.parserSchemaVersion and update the golden hash "
                           + "in ParseCacheSchemaTests.testPersistedParserOutputMatchesSchemaGolden.")
    }

    func testEnvelopeKeepsOnlyCompressedPayloadBytes() throws {
        let entries = Dictionary(uniqueKeysWithValues: (0..<1024).map {
            ("message-\($0)", String(repeating: "usage-model-timestamp-", count: 8) + "\($0)")
        })
        let url = root.appendingPathComponent("compressed.plist")
        try ParseCacheStore.save(entries, to: url, calendar: ParseCacheCalendarIdentity(calendar))
        let disk = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), format: nil) as? [String: Any])
        let payload = try XCTUnwrap(disk["payload"] as? Data)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let uncompressedSize = try encoder.encode(entries).count
        XCTAssertEqual(disk["version"] as? Int, 3)
        XCTAssertEqual(disk["rawSize"] as? Int, uncompressedSize)
        XCTAssertLessThan(payload.count, uncompressedSize / 2,
                          "Do not copy the full encoded usage into a second large envelope.")
        XCTAssertEqual(ParseCacheStore.load([String: String].self, from: url,
                                            calendar: ParseCacheCalendarIdentity(calendar)), entries)
    }

    func testSchemaTwoUnkeyedAllKindHourlyTotalsAreRejectedAndReparsed() async throws {
        let cacheURL = root.appendingPathComponent("claude-schema-two.plist")
        let now = reference
        func parser() -> ClaudeJSONLParser {
            ClaudeJSONLParser(calendar: calendar, now: { now }, cacheURL: cacheURL)
        }
        let text = "{\"type\":\"assistant\",\"timestamp\":\"2026-07-06T00:30:00Z\","
            + "\"message\":{\"model\":\"claude-sonnet-4-5\",\"usage\":{\"input_tokens\":13,"
            + "\"output_tokens\":17,\"cache_read_input_tokens\":23}}}\n"
        let url = try write("schema-two-unkeyed.jsonl", text)
        let logs = [LogSource(providerID: .claudeCode, url: url)]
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

    private func claudeEntries() async throws -> [String: ClaudeJSONLParser.FileCacheEntry] {
        let first = try write("claude-a.jsonl", [
            ClaudeFixtures.assistantLine, ClaudeFixtures.duplicateAssistantBlocks,
            ClaudeFixtures.sidechainLine, ClaudeFixtures.malformedLine
        ].joined(separator: "\n") + "\n")
        let second = try write("claude-b.jsonl", [
            claudeTTLLine("2026-07-05T23:59:00Z", output: 11),
            claudeTTLLine("2026-07-06T00:01:00Z", output: 19),
            #"{"type":"assistant","timestamp":"2026-07-06T10:00:00Z","message":{"model":"claude-sonnet-4-5","usage":"#
                + #"{"input_tokens":13,"output_tokens":17,"cache_read_input_tokens":23}}}"#
        ].joined(separator: "\n") + "\n")
        let now = reference
        let url = root.appendingPathComponent("claude.plist")
        let parser = ClaudeJSONLParser(calendar: calendar, now: { now }, cacheURL: url)
        _ = await parser.parse(logSources: [first, second].map { LogSource(providerID: .claudeCode, url: $0) })
        let entries = try XCTUnwrap(ParseCacheStore.load([String: ClaudeJSONLParser.FileCacheEntry].self,
            from: url, calendar: ParseCacheCalendarIdentity(calendar)))
        XCTAssertEqual(entries.count, 2, "The golden must cover both persisted Claude files.")
        return entries
    }

    private func codexEntries() async throws -> [String: CodexJSONLParser.FileCacheEntry] {
        let first = try write("codex-a.jsonl", ([
            #"{"timestamp":"2026-07-06T09:00:00Z","type":"turn_context","payload":"#
                + #"{"model":"gpt-5.5","service_tier":"fast"}}"#
        ] + CodexFixtures.d5CumulativeSequence()).joined(separator: "\n") + "\n")
        let second = try write("codex-b.jsonl", [
            #"{"timestamp":"2026-07-05T23:59:00Z","type":"turn_context","payload":"#
                + #"{"model":"gpt-6.1-sol","service_tier":"flex"}}"#,
            CodexFixtures.creditsAndResetBank(), CodexFixtures.purchasableCreditsBalanceOnly(),
            CodexFixtures.a3QuotaEvent(timestamp: "2026-07-06T13:00:00Z")
        ].joined(separator: "\n") + "\n")
        let cached = try write("codex-cached.jsonl", CodexFixtures.twoTokenCountEvents() + "\n")
        let compressed = root.appendingPathComponent("codex-c.jsonl.zst")
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "usage.jsonl", withExtension: "zst"))
        try Data(contentsOf: fixture).write(to: compressed)
        let now = reference
        let url = root.appendingPathComponent("codex.plist")
        let parser = CodexJSONLParser(calendar: calendar, now: { now }, cacheURL: url)
        _ = await parser.parse(logSources: [first, second, cached, compressed].map {
            LogSource(providerID: .codex, url: $0, sessionID: $0.lastPathComponent)
        })
        let entries = try XCTUnwrap(ParseCacheStore.load([String: CodexJSONLParser.FileCacheEntry].self,
            from: url, calendar: ParseCacheCalendarIdentity(calendar)))
        XCTAssertEqual(entries.count, 4, "The golden must cover plain and compressed persisted Codex files.")
        return entries
    }

    private func write(_ name: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func claudeTTLLine(_ timestamp: String, output: Int) -> String {
        "{\"type\":\"assistant\",\"timestamp\":\"\(timestamp)\","
            + "\"message\":{\"id\":\"ttl\",\"model\":\"claude-opus-4-5\","
            + "\"usage\":{\"input_tokens\":3,\"output_tokens\":\(output),\"cache_read_input_tokens\":5,"
            + "\"cache_creation_input_tokens\":7,\"cache_creation\":{\"ephemeral_1h_input_tokens\":2}}}}"
    }

    private func normalizedEntries<Entry: Encodable>(_ entries: [String: Entry]) throws -> [Any] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        // Encode actual persisted types, so added output fields are automatically covered.
        let json = try JSONSerialization.jsonObject(with: encoder.encode(Array(entries.values)))
        let values = try XCTUnwrap(json as? [Any])
        return try sortedCanonical(values.map { try normalized($0) })
    }

    private func normalized(_ value: Any, key: String = "") throws -> Any {
        if let dictionary = value as? [String: Any] {
            // Fixture message/session identities are deterministic parser output. Keep both
            // dictionary keys and values; canonicalData sorts keys before hashing them.
            let excluded = ["modificationDate", "fileIdentifier", "device", "discoveryIdentifier"]
            return try dictionary.reduce(into: [String: Any]()) { result, pair in
                if !excluded.contains(pair.key) {
                    result[pair.key] = try normalized(pair.value, key: pair.key)
                }
            }
        }
        if let array = value as? [Any] {
            // Codable represents Date-keyed dictionaries as alternating key/value arrays.
            // Sort whole pairs, preserving which usage belongs to each day/hour.
            if ["dailyUsage", "dailyModelUsage", "dailyReportedTotals", "hourlyTotals"].contains(key) {
                XCTAssertEqual(array.count % 2, 0)
                guard array.count % 2 == 0 else { throw CocoaError(.coderInvalidValue) }
                let pairs = try stride(from: 0, to: array.count, by: 2).map {
                    [try normalized(array[$0]), try normalized(array[$0 + 1])]
                }
                return try sortedCanonical(pairs)
            }
            return try array.map { try normalized($0) }
        }
        return value
    }

    private func sortedCanonical(_ values: [Any]) throws -> [Any] {
        try values.map { (value: $0, data: try canonicalData($0)) }
            .sorted { $0.data.lexicographicallyPrecedes($1.data) }.map(\.value)
    }

    private func canonicalData(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
    }
}

extension ParseCacheSchemaTests {
    func testLargeDecodeUsesOneOutputAllocation() throws {
        guard try runMemoryTestInFreshProcess(#function) else { return }
        let rawSize = 48 * 1024 * 1024
        let payload = try compressedZeros(count: rawSize)
        let before = try startFootprintInterval()
        let decoded = try XCTUnwrap(ParseCacheStore.decompress(payload, rawSize: rawSize))
        let after = try footprintInfo()
        let growth = Int64(after.ri_interval_max_phys_footprint) - Int64(before)
        let bound = Int64(rawSize + 1_835_008)
        let reading = "large-decode peak growth bytes: \(growth); bound bytes: \(bound); "
            + "headroom bytes: \(bound - growth); before: \(before); after: \(after.ri_phys_footprint)"
        print(reading)
        XCTAssertEqual(decoded.count, rawSize)
        XCTAssertTrue(decoded.allSatisfy { $0 == 0 })
        // M1 Max calibration, 2026-12-08: correct max is raw + 966,704 B
        // (98,328 B spread over 10 full runs); append is raw + 2,736,152 B.
        // The raw + 1,835,008 B midpoint leaves 868,304 B headroom and
        // 901,144 B append overshoot, each about 9x the observed spread.
        XCTAssertLessThan(growth, bound,
                          "Growing and copying the raw plist must not retain multiple output allocations. \(reading)")
    }

    func testForgedLargeStreamCannotGrowPeakFootprint() throws {
        guard try runMemoryTestInFreshProcess(#function) else { return }
        // Encode incrementally so the fixture never raises the process peak by 768 MiB.
        let payload = try compressedZeros(count: 768 * 1024 * 1024)
        XCTAssertLessThan(payload.count, 1024 * 1024)
        let before = try startFootprintInterval()
        let decoded = ParseCacheStore.decompress(payload, rawSize: 4096)
        let after = try footprintInfo()
        let growth = Int64(after.ri_interval_max_phys_footprint) - Int64(before)
        let bound: Int64 = 32 * 1024 * 1024
        let reading = "forged-stream peak growth bytes: \(growth); bound bytes: \(bound); "
            + "headroom bytes: \(bound - growth); compressed bytes: \(payload.count)"
        print(reading)
        XCTAssertNil(decoded)
        XCTAssertLessThan(growth, bound,
                          "Reject excess output before allocating it, even when the final size check rejects it. "
                              + reading)
    }

    func testRejectsASecondStreamAfterTheEndMarker() throws {
        let payload = try compressedZeros(count: 4096)
        XCTAssertEqual(ParseCacheStore.decompress(payload, rawSize: 4096)?.count, 4096)
        XCTAssertNil(ParseCacheStore.decompress(payload + payload, rawSize: 4096))
    }

    func testRejectsUnderstatedOverstatedAndUnboundedRawSizes() throws {
        let (url, original) = try cacheEnvelope()
        let payload = try XCTUnwrap(original["payload"] as? Data)
        let rawSize = try (payload as NSData).decompressed(using: .lzfse).length
        for size in [-1, 0, rawSize - 1, rawSize + 1, 64 * 1024 * 1024 + 1, Int.max] {
            var envelope = original
            envelope["rawSize"] = size
            try writeEnvelope(envelope, to: url)
            XCTAssertNil(ParseCacheStore.load([String: String].self, from: url,
                calendar: ParseCacheCalendarIdentity(calendar)), "Accepted raw size \(size)")
        }
    }

    func testRejectsMalformedLZFSEWithValidDigest() throws {
        let (url, original) = try cacheEnvelope()
        let payload = try XCTUnwrap(original["payload"] as? Data)
        for (index, malformed) in [Data(), Data("not-lzfse".utf8), Data(payload.dropLast()),
                                   Data("invalid-stream-bvx$".utf8), payload + Data([0xff])].enumerated() {
            var envelope = original
            envelope["payload"] = malformed
            envelope["digest"] = Data(SHA256.hash(data: malformed))
            try writeEnvelope(envelope, to: url)
            XCTAssertNil(ParseCacheStore.load([String: String].self, from: url,
                calendar: ParseCacheCalendarIdentity(calendar)), "Malformed stream case \(index)")
        }
    }

    func testRejectsOversizedPayloadAndDoesNotReplaceCacheOnOversizedSave() throws {
        let (url, original) = try cacheEnvelope()
        let good = try Data(contentsOf: url)
        let entries = ["large": Data(repeating: 0x61, count: 64 * 1024 * 1024)]
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let raw = try encoder.encode(entries)
        XCTAssertGreaterThan(raw.count, 64 * 1024 * 1024)
        var envelope = original
        let payload = try (raw as NSData).compressed(using: .lzfse) as Data
        envelope["payload"] = payload
        envelope["digest"] = Data(SHA256.hash(data: payload))
        for declaredSize in [raw.count, 64 * 1024 * 1024, 1] {
            envelope["rawSize"] = declaredSize
            try writeEnvelope(envelope, to: url)
            XCTAssertNil(ParseCacheStore.load([String: Data].self, from: url,
                calendar: ParseCacheCalendarIdentity(calendar)), "Accepted oversized output with size \(declaredSize)")
        }
        try good.write(to: url)
        XCTAssertThrowsError(try ParseCacheStore.save(entries, to: url,
            calendar: ParseCacheCalendarIdentity(calendar)))
        XCTAssertEqual(try Data(contentsOf: url), good)
    }

    func testRejectsTruncatedMalformedAndMissingSizeEnvelopes() throws {
        let (url, original) = try cacheEnvelope()
        let good = try Data(contentsOf: url)
        for data in [Data(good.prefix(20)), Data("not a plist".utf8)] {
            try data.write(to: url)
            XCTAssertNil(ParseCacheStore.load([String: String].self, from: url,
                calendar: ParseCacheCalendarIdentity(calendar)))
        }
        for key in ["rawSize", "payload", "digest", "parserSchemaVersion"] {
            var envelope = original
            envelope.removeValue(forKey: key)
            try writeEnvelope(envelope, to: url)
            XCTAssertNil(ParseCacheStore.load([String: String].self, from: url,
                calendar: ParseCacheCalendarIdentity(calendar)), "Accepted missing \(key)")
        }
    }

    private func cacheEnvelope() throws -> (URL, [String: Any]) {
        let url = root.appendingPathComponent("bounded.plist")
        try ParseCacheStore.save(["usage": String(repeating: "tokens", count: 100)],
            to: url, calendar: ParseCacheCalendarIdentity(calendar))
        let envelope = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), format: nil) as? [String: Any])
        return (url, envelope)
    }

    private func writeEnvelope(_ envelope: [String: Any], to url: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: envelope, format: .binary, options: 0).write(to: url)
    }
}
