import XCTest
@testable import AIUsageDashboardCore

final class ClineMessagesParserTests: XCTestCase {
    private var tempDirectory: URL!
    private var utcCalendar: Calendar!

    override func setUp() {
        super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(identifier: "UTC")!
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDirectory)
        super.tearDown()
    }

    private func writeFixture(_ content: String, sessionID: String) -> URL {
        let sessionDir = tempDirectory.appendingPathComponent(sessionID, isDirectory: true)
        try? FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        let url = sessionDir.appendingPathComponent("\(sessionID).messages.json")
        try? content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func makeSource(url: URL, sessionID: String) -> LogSource {
        LogSource(providerID: .cline, url: url, sessionID: sessionID)
    }

    private func referenceNow() -> Date {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 7
        comps.day = 6
        comps.hour = 12
        comps.minute = 0
        comps.second = 0
        comps.timeZone = TimeZone(identifier: "UTC")
        return utcCalendar.date(from: comps)!
    }

    private func date(_ dayString: String, hour: Int) -> Date {
        let parts = dayString.split(separator: "-").compactMap { Int($0) }
        return utcCalendar.date(from: DateComponents(
            timeZone: utcCalendar.timeZone,
            year: parts[0],
            month: parts[1],
            day: parts[2],
            hour: hour
        ))!
    }

    private func millis(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970 * 1000)
    }

    private func makeParser(now: Date? = nil, maxFileSizeBytes: UInt64 = 16 * 1024 * 1024) -> ClineMessagesParser {
        let fixed = now ?? referenceNow()
        return ClineMessagesParser(calendar: utcCalendar, now: { fixed }, maxFileSizeBytes: maxFileSizeBytes)
    }

    func testDropsNegativeCostsWithoutDroppingTokens() async throws {
        let timestamp = millis(referenceNow())
        let messages = [0.50, -3.00, 1.25, 0.0].enumerated().map { index, cost in
            """
            {"id":"cost-\(index)","ts":\(timestamp),"metrics":{"inputTokens":10,"cost":\(cost)}}
            """
        }.joined(separator: ",")
        let sessionID = "bad-costs"
        let url = writeFixture("{\"messages\":[\(messages)]}", sessionID: sessionID)
        let usage = await makeParser().parse(logSources: [makeSource(url: url, sessionID: sessionID)])

        XCTAssertEqual(usage.totalCost, 1.75, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(usage.dailyCosts[utcCalendar.startOfDay(for: referenceNow())]),
                       1.75, accuracy: 0.0001)
        XCTAssertEqual(usage.today.totalTokens, 40)
        XCTAssertTrue(usage.warnings.isEmpty)
    }

    func testZeroCostIsRetainedInDailyBucket() async throws {
        let sessionID = "zero-cost"
        let url = writeFixture("""
            {"messages":[{"id":"zero","ts":\(millis(referenceNow())),"metrics":{"inputTokens":10,"cost":0}}]}
            """, sessionID: sessionID)
        let usage = await makeParser().parse(logSources: [makeSource(url: url, sessionID: sessionID)])

        XCTAssertEqual(try XCTUnwrap(usage.dailyCosts[utcCalendar.startOfDay(for: referenceNow())]), 0)
        XCTAssertEqual(usage.today.totalTokens, 10)
    }

    func testParsesAssistantMessagesWithCostAndMillisTimestamps() async {
        let sessionID = "1783325327533_test"
        let url = writeFixture(ClineFixtures.twoAssistantMessages(sessionID: sessionID), sessionID: sessionID)
        let usage = await makeParser().parse(logSources: [makeSource(url: url, sessionID: sessionID)])

        XCTAssertEqual(usage.lifetime.inputTokens, 300)
        XCTAssertEqual(usage.lifetime.outputTokens, 150)
        XCTAssertEqual(usage.lifetime.cacheReadTokens, 50)
        XCTAssertEqual(usage.lifetime.cacheCreationTokens, 25)
        XCTAssertEqual(usage.lifetime.totalTokens, 475)
        XCTAssertEqual(usage.totalCost, 0.03, accuracy: 0.0001)
        XCTAssertEqual(usage.today.totalTokens, 475)
        XCTAssertEqual(usage.week.totalTokens, 475)
        XCTAssertEqual(usage.month.totalTokens, 475)
        XCTAssertTrue(usage.warnings.isEmpty)
    }

    func testDedupesMessagesByIDAcrossFiles() async {
        let sessionA = "1783325327533_a"
        let sessionB = "1783325327533_b"
        let urlA = writeFixture(ClineFixtures.duplicateMessage(sessionID: sessionA), sessionID: sessionA)
        let urlB = writeFixture(ClineFixtures.duplicateMessage(sessionID: sessionB), sessionID: sessionB)
        let usage = await makeParser().parse(logSources: [
            makeSource(url: urlA, sessionID: sessionA),
            makeSource(url: urlB, sessionID: sessionB),
        ])

        XCTAssertEqual(usage.lifetime.totalTokens, 160)
        XCTAssertEqual(usage.totalCost, 0.01, accuracy: 0.0001)
    }

    func testSkipsMessagesWithoutMetrics() async {
        let sessionID = "1783325327533_nom"
        let url = writeFixture(ClineFixtures.messageWithoutMetrics(sessionID: sessionID), sessionID: sessionID)
        let usage = await makeParser().parse(logSources: [makeSource(url: url, sessionID: sessionID)])

        XCTAssertEqual(usage.lifetime.totalTokens, 15)
        XCTAssertEqual(usage.totalCost, 0.001, accuracy: 0.0001)
    }

    func testMalformedJSONWarningNamesOnlyTheFile() async throws {
        let sessionID = "1783325327533_bad"
        let url = writeFixture(ClineFixtures.malformedJSON, sessionID: sessionID)
        let usage = await makeParser().parse(logSources: [makeSource(url: url, sessionID: sessionID)])

        XCTAssertEqual(usage.lifetime.totalTokens, 0)
        XCTAssertEqual(usage.warnings.count, 1)
        let warning = try XCTUnwrap(usage.warnings.first)
        XCTAssertEqual(warning.level, .warning)
        XCTAssertEqual(warning.message, "Failed to parse \(url.lastPathComponent)")
        XCTAssertFalse(warning.message.contains(url.deletingLastPathComponent().path))
    }

    func testBucketsDailyTotalsByMessageTimestamp() async {
        let now = referenceNow()
        let sessionID = "1783325327533_win"
        let url = writeFixture(
            ClineFixtures.windowBucketMessages(referenceNow: now, sessionID: sessionID),
            sessionID: sessionID
        )
        let usage = await makeParser(now: now).parse(logSources: [makeSource(url: url, sessionID: sessionID)])

        XCTAssertEqual(usage.lifetime.totalTokens, 100)
        XCTAssertEqual(usage.today.totalTokens, 10)
        XCTAssertEqual(usage.week.totalTokens, 30)
        XCTAssertEqual(usage.month.totalTokens, 60)
        XCTAssertEqual(usage.dailyTotals.values.reduce(0, +), 100)
        XCTAssertEqual(usage.totalCost, 0.004, accuracy: 0.0001)
    }

    func testBucketsHourlyTotalsWithinFourteenDayWindow() async {
        let hour = date("2026-07-06", hour: 5)
        let sameHour = hour.addingTimeInterval(30 * 60)
        let oldHour = date("2026-06-20", hour: 5)
        let sessionID = "1783325327533_hourly"
        let content = """
        {"version":1,"sessionId":"\(sessionID)","messages":[
          {"id":"recent-a","role":"assistant","ts":\(millis(hour)),"metrics":{"inputTokens":10,"outputTokens":0,"cacheReadTokens":0,"cacheWriteTokens":0,"cost":0.001}},
          {"id":"recent-b","role":"assistant","ts":\(millis(sameHour)),"metrics":{"inputTokens":20,"outputTokens":0,"cacheReadTokens":0,"cacheWriteTokens":0,"cost":0.001}},
          {"id":"old","role":"assistant","ts":\(millis(oldHour)),"metrics":{"inputTokens":40,"outputTokens":0,"cacheReadTokens":0,"cacheWriteTokens":0,"cost":0.001}}
        ]}
        """
        let url = writeFixture(content, sessionID: sessionID)

        let usage = await makeParser(now: referenceNow()).parse(logSources: [makeSource(url: url, sessionID: sessionID)])

        XCTAssertEqual(usage.hourlyTotals?[hour], 30)
        XCTAssertNil(usage.hourlyTotals?[oldHour])
        XCTAssertEqual(usage.hourlyTotals?.values.reduce(0, +), 30)
    }

    func testOversizedFileIsSkippedWithWarning() async {
        let sessionID = "1783325327533_large"
        let url = writeFixture(ClineFixtures.twoAssistantMessages(sessionID: sessionID), sessionID: sessionID)
        let source = makeSource(url: url, sessionID: sessionID)
        let usage = await makeParser(maxFileSizeBytes: 10).parse(logSources: [source])

        XCTAssertEqual(usage.lifetime.totalTokens, 0)
        XCTAssertEqual(usage.totalCost, 0, accuracy: 0.0001)
        XCTAssertEqual(usage.warnings.count, 1)
        let message = usage.warnings.first?.message ?? ""
        XCTAssertTrue(message.contains(url.lastPathComponent), "warning should name the file: \(message)")
        XCTAssertTrue(
            message.contains("exceeds") || message.contains("size"),
            "warning should mention the size cap: \(message)"
        )
    }

    func testLargeConfiguredLimitsStillReadSmallSessions() async throws {
        let sessionID = "1783325327533_large_limit"
        let url = tempDirectory.appendingPathComponent("\(sessionID).messages.json")
        try ClineFixtures.twoAssistantMessages(sessionID: sessionID).write(to: url, atomically: true, encoding: .utf8)
        let source = makeSource(url: url, sessionID: sessionID)

        for limit in [UInt64(Int.max), UInt64.max] {
            let usage = await makeParser(maxFileSizeBytes: limit).parse(logSources: [source])

            XCTAssertEqual(usage.lifetime.allTokensIncludingCacheReads, 525, "limit: \(limit)")
            XCTAssertEqual(usage.lifetime.totalTokens, 475, "limit: \(limit)")
            XCTAssertEqual(usage.lifetime.cacheReadTokens, 50, "limit: \(limit)")
            XCTAssertTrue(usage.warnings.isEmpty, "limit: \(limit)")
        }
    }

    func testSymlinkedOversizedFileIsSkippedWithWarning() async throws {
        let sessionID = "1783325327533_symlink"
        let targetSessionID = "1783325327533_target"
        let targetFixture = ClineFixtures.twoAssistantMessages(sessionID: targetSessionID)
        let targetURL = writeFixture(targetFixture, sessionID: targetSessionID)

        let sessionDir = tempDirectory.appendingPathComponent(sessionID, isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        let symlinkURL = sessionDir.appendingPathComponent("\(sessionID).messages.json")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetURL)

        let source = makeSource(url: symlinkURL, sessionID: sessionID)
        let usage = await makeParser(maxFileSizeBytes: 10).parse(logSources: [source])

        XCTAssertEqual(usage.lifetime.totalTokens, 0)
        let expectedWarning = "\(symlinkURL.lastPathComponent): file exceeds maximum 10 bytes; skipped"
        XCTAssertEqual(usage.warnings.map(\.message), [expectedWarning])
    }
}
