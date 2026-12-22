import XCTest
@testable import AIUsageDashboardCore

/// Issue #80: the headline token count excludes cache reads, which sit in their own field.
/// Cost and value keep pricing every kind, so the same day is worth the same dollars.
final class CacheReadHeadlineTests: XCTestCase {
    private var tempDirectory: URL!
    private var utc: Calendar!
    private let now = ISO8601DateFormatter().date(from: "2026-07-06T12:00:00Z")!

    override func setUp() {
        super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDirectory)
        super.tearDown()
    }

    /// A day of mostly cache reads, as a long Claude Code session produces: 3,500 tokens of
    /// new work and 100,000 re-read from cache.
    private func parseMostlyCacheReadDay() async throws -> ClaudeJSONLParser.AggregateUsage {
        let lines = [
            ClaudeFixtures.usageLine(id: "msg_a", input: 600, output: 300, cache: (read: 60_000, creation: 1_500),
                                     timestamp: "2026-07-06T09:00:00.000Z"),
            ClaudeFixtures.usageLine(id: "msg_b", input: 400, output: 200, cache: (read: 40_000, creation: 500),
                                     timestamp: "2026-07-06T09:30:00.000Z")
        ]
        let url = tempDirectory.appendingPathComponent("cache-heavy.jsonl")
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        let fixedNow = now
        let parser = ClaudeJSONLParser(calendar: utc, now: { fixedNow })
        return await parser.parse(logSources: [LogSource(providerID: .claudeCode, url: url, sessionID: "s")])
    }

    func testHeadlineExcludesCacheReadsOnEverySurfaceCount() async throws {
        let usage = try await parseMostlyCacheReadDay()
        let day = utc.startOfDay(for: now)
        let hour = ISO8601DateFormatter().date(from: "2026-07-06T09:00:00Z")!

        XCTAssertEqual(usage.today.totalTokens, 3_500, "headline is input + output + cache writes")
        XCTAssertEqual(usage.today.cacheReadTokens, 100_000, "cache reads kept on their own")
        XCTAssertEqual(usage.today.allTokensIncludingCacheReads, 103_500)
        XCTAssertEqual(usage.dailyTotals[day], 3_500, "Burn tab and chart day counts use the headline")
        XCTAssertEqual(usage.hourlyTotals?[hour], 3_500, "hour buckets use the headline")
    }

    func testSameDayKeepsSameDollarValue() async throws {
        let usage = try await parseMostlyCacheReadDay()
        let day = utc.startOfDay(for: now)
        let pricing = PricingEngine()
        // Priced kind by kind from the seed rate for claude-sonnet-4-6 ($/M):
        // input 3.00, cache read 0.30, cache write 3.75, output 15.00.
        let expected = (1_000 * 3.00 + 100_000 * 0.30 + 2_000 * 3.75 + 500 * 15.00) / 1_000_000
        let models = try XCTUnwrap(usage.dailyModelUsage[day])
        let modelUsage = try XCTUnwrap(models.values.first)
        let cost = try XCTUnwrap(pricing.cost(model: "claude-sonnet-4-6", tokens: modelUsage))
        XCTAssertEqual(cost, expected, accuracy: 1e-12, "cache reads are still priced")

        let snapshot = ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude", authStatus: .authenticated,
            todayUsage: usage.today, weekUsage: usage.week,
            dailyTotals: usage.dailyTotals,
            dailyModelUsage: [day: ["claude-sonnet-4-6": modelUsage]]
        )
        let days = UsageAnalytics.costDays(for: snapshot, pricing: pricing, calendar: utc, today: now)
        XCTAssertEqual(try XCTUnwrap(days[day]).usd, expected, accuracy: 1e-12)
        XCTAssertEqual(days[day]?.unpricedTokens, 0, "headline day total matches the model breakdown")
    }

    func testCacheReadOnlyUsageIsKnownZeroNotUnavailable() {
        let usage = TokenUsage(cacheReadTokens: 5_000, confidence: .localParsed)
        XCTAssertEqual(usage.totalTokens, 0)
        XCTAssertEqual(usage.allTokensIncludingCacheReads, 5_000)
        XCTAssertNil(TokenUsage(confidence: .unavailable).totalTokens)
    }

    func testCursorEventHeadlineExcludesCacheReads() {
        let event = CursorUsageEvent(date: now, model: "m", inputTokens: 10, cacheWriteTokens: 20,
                                     cacheReadTokens: 9_000, outputTokens: 30, cost: 0)
        XCTAssertEqual(event.totalTokens, 60)
    }

    func testAgentSnapshotCarriesCacheReadsOnTheirOwnField() throws {
        let today = TokenUsage(inputTokens: 1_000, outputTokens: 500, cacheReadTokens: 100_000,
                               cacheCreationTokens: 2_000, confidence: .localParsed)
        let provider = ProviderSnapshot(providerID: .claudeCode, displayName: "Claude",
                                        authStatus: .authenticated, todayUsage: today, weekUsage: today)
        let agent = AgentSnapshotWriter.buildSnapshot(from: [provider], generatedAt: now, quotaSamples: [])
        let row = try XCTUnwrap(agent.providers.first)
        XCTAssertEqual(row.tokensToday, 3_500)
        XCTAssertEqual(row.cacheReadTokensToday, 100_000)

        let json = try XCTUnwrap(String(data: JSONEncoder().encode(agent), encoding: .utf8))
        XCTAssertTrue(json.contains("\"cacheReadTokensToday\":100000"))
        let decoded = try JSONDecoder().decode(AgentProvider.self, from: Data(
            #"{"id":"x","displayName":"X","windows":[],"tokensToday":5}"#.utf8))
        XCTAssertNil(decoded.cacheReadTokensToday, "older snapshots without the field still decode")
    }

    /// Codex lines without `total_tokens`: the raw reported total keeps cached input, and the
    /// day and hour counts subtract cache reads exactly once.
    func testCodexMissingReportedTotalSubtractsCacheReadsOnce() async throws {
        let line = #"{"timestamp":"2026-07-06T09:00:00.000Z","type":"event_msg","payload":{"type":"token_count","#
            + #""info":{"last_token_usage":{"input_tokens":1000,"cached_input_tokens":800,"#
            + #""output_tokens":100,"reasoning_output_tokens":0}},"rate_limits":null}}"#
        let url = tempDirectory.appendingPathComponent("codex-no-total.jsonl")
        try line.write(to: url, atomically: true, encoding: .utf8)
        let fixedNow = now
        let parser = CodexJSONLParser(calendar: utc, now: { fixedNow })
        let usage = await parser.parse(logSources: [LogSource(providerID: .codex, url: url, sessionID: "s")])
        let hour = ISO8601DateFormatter().date(from: "2026-07-06T09:00:00Z")!

        XCTAssertEqual(usage.deltaReportedTotalTokens, 1_100, "raw diagnostic total keeps cached input")
        XCTAssertEqual(usage.today.totalTokens, 300)
        XCTAssertEqual(usage.dailyTotals[utc.startOfDay(for: now)], 300, "cache reads subtracted once")
        XCTAssertEqual(usage.hourlyTotals?[hour], 300)
    }

    func testCodexReportedTotalDoesNotOverrideHeadlineComponents() async throws {
        let line = #"{"timestamp":"2026-07-06T09:00:00Z","type":"event_msg","payload":{"type":"token_count","#
            + #""info":{"last_token_usage":{"input_tokens":1000,"cached_input_tokens":800,"#
            + #""output_tokens":100,"reasoning_output_tokens":0,"total_tokens":1200}}}}"#
        let url = tempDirectory.appendingPathComponent("codex-different-total.jsonl")
        try line.write(to: url, atomically: true, encoding: .utf8)
        let fixedNow = now
        let parser = CodexJSONLParser(calendar: utc, now: { fixedNow })
        let usage = await parser.parse(logSources: [LogSource(providerID: .codex, url: url, sessionID: "s")])
        XCTAssertEqual(usage.deltaReportedTotalTokens, 1_200)
        XCTAssertEqual(usage.today.totalTokens, 300)
        XCTAssertEqual(usage.dailyTotals[utc.startOfDay(for: now)], 300)
        XCTAssertEqual(usage.hourlyTotals?.values.first, 300)
    }

    func testCacheReadsStillCountTowardTokenGoalAndStreak() {
        let fixture = BurnFixtures()
        let yesterday = TokenUsage(inputTokens: 50, cacheReadTokens: 50, confidence: .localParsed)
        let today = TokenUsage(inputTokens: 10, cacheReadTokens: 110, confidence: .localParsed)
        let snapshot = ProviderSnapshot(
            providerID: .codex, displayName: "Codex", authStatus: .authenticated,
            todayUsage: today, weekUsage: today.merging(yesterday), lastSyncedAt: fixture.now,
            dailyTotals: [fixture.day(-1): 50, fixture.day(0): 10],
            dailyModelUsage: [fixture.day(-1): ["test-model": yesterday], fixture.day(0): ["test-model": today]]
        )
        let burn = fixture.evaluate([snapshot], plans: [:]).snapshot
        XCTAssertEqual(burn.today.tokens, 10)
        XCTAssertEqual(burn.today.goal?.target, 100)
        XCTAssertEqual(burn.today.progress, 1.2)
        XCTAssertTrue(burn.today.goalHit)
    }

    func testCursorCacheOnlyDayStillCountsTowardUnpricedShare() {
        let day = utc.startOfDay(for: now)
        let claude = ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude", authStatus: .authenticated,
            todayUsage: .unavailable, weekUsage: .unavailable, dailyTotals: [day: 100],
            dailyModelUsage: [day: ["priced": TokenUsage(inputTokens: 100, confidence: .localParsed)]]
        )
        let cursor = ProviderSnapshot(
            providerID: .cursor, displayName: "Grok Build", authStatus: .authenticated,
            todayUsage: .unavailable, weekUsage: .unavailable,
            dailyTotals: [day: 0], dailyCacheReadTotals: [day: 300]
        )
        let pricing = PricingEngine(table: PricingTable(rates: [
            "priced": PricingRate(inputPerMillion: 1, cachedInputPerMillion: 0.1, outputPerMillion: 5)
        ]))
        let cost = UsageAnalytics.costSummary(snapshots: [claude, cursor], range: .sevenDay,
                                              pricing: pricing, calendar: utc, now: now)
        XCTAssertEqual(cost.todayExcludedShare, 0.75)
        XCTAssertEqual(cost.todayUSD, 0.0001)
    }

    func testLegacyCursorHistoryWithoutBreakdownIsKeptOnlyForAllKindMath() throws {
        let day = utc.startOfDay(for: now)
        let legacy = ProviderSnapshot(
            providerID: .cursor, displayName: "Grok Build", authStatus: .authenticated,
            todayUsage: .unavailable, weekUsage: .unavailable,
            dailyTotals: [day: 1_100], hourlyTotals: [day: 1_100]
        )
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        json.removeValue(forKey: "headlineExcludesCacheReads")
        let legacyData = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(ProviderSnapshot.self, from: legacyData)
        let roundTrip = try JSONDecoder().decode(ProviderSnapshot.self, from: JSONEncoder().encode(decoded))
        XCTAssertNil(roundTrip.dailyTotals)
        XCTAssertNil(roundTrip.hourlyTotals)
        let month = try XCTUnwrap(utc.dateInterval(of: .month, for: now))
        XCTAssertEqual(UsageAnalytics.monthToDateAllTokens(roundTrip, month: month, now: now), 1_100)
    }

    func testLegacyAccountKeepsTodayUsageButWithholdsUnsplitHistory() throws {
        let day = utc.startOfDay(for: now)
        let usage = TokenUsage(inputTokens: 100, cacheReadTokens: 1_000, confidence: .localParsed)
        let account = ProviderAccountUsage(id: "sample", label: "Sample", quotaWindows: [],
                                           todayUsage: usage, dailyTotals: [day: 1_100])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(account)) as? [String: Any])
        json.removeValue(forKey: "headlineExcludesCacheReads")
        let legacyData = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(ProviderAccountUsage.self, from: legacyData)
        XCTAssertNil(decoded.dailyTotals)
        XCTAssertEqual(decoded.todayUsage.totalTokens, 100)
        XCTAssertEqual(decoded.todayUsage.cacheReadTokens, 1_000)
    }

    /// Legacy (no model detail) value: a cache-read-only day this month, with uncached use
    /// last month in the rolling window, keeps the dollar value the all-kind scaling gave.
    func testLegacyMonthValueKeepsCacheOnlyDaysPriced() throws {
        let lastMonth = utc.date(from: DateComponents(year: 2026, month: 6, day: 20))!
        let thisMonth = utc.date(from: DateComponents(year: 2026, month: 7, day: 5))!
        let rolling = TokenUsage(inputTokens: 1_000, outputTokens: 0, cacheReadTokens: 100_000,
                                 cacheCreationTokens: 0, confidence: .localParsed)
        let snapshot = ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude", authStatus: .authenticated,
            todayUsage: .unavailable, weekUsage: .unavailable, monthUsage: rolling,
            dailyTotals: [lastMonth: 1_000, thisMonth: 0],
            dailyCacheReadTotals: [thisMonth: 100_000]
        )
        let pricing = PricingEngine()
        let price = try XCTUnwrap(pricing.cost(model: "claude-sonnet-4-6", tokens: rolling))
        // Before #80 the day totals held every kind: 100,000 of 101,000 rolling tokens are MTD.
        let expected = price * 100_000 / 101_000
        XCTAssertGreaterThan(expected, 0)

        let multiple = try XCTUnwrap(UsageAnalytics.burnMonthMultiple(
            snapshots: [snapshot], monthlyPlanUSD: [.claudeCode: 1], pricing: pricing, now: now, calendar: utc))
        XCTAssertEqual(multiple, expected, accuracy: 1e-12, "Burn")

        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let scorecard = MaxxerValueEngine.scorecard(
            snapshots: [snapshot], planCosts: MaxxerPlanCostStore(defaults: defaults), now: now, pricing: pricing)
        let value = try XCTUnwrap(scorecard.providers.first?.apiEquivalentUSD)
        XCTAssertEqual(value, expected, accuracy: 1e-12, "Maxxer")

        // A snapshot saved before #80 (all-kind day totals, no cache field) prices the same.
        let saved = ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude", authStatus: .authenticated,
            todayUsage: .unavailable, weekUsage: .unavailable, monthUsage: rolling,
            dailyTotals: [lastMonth: 1_000, thisMonth: 100_000]
        )
        let savedMultiple = try XCTUnwrap(UsageAnalytics.burnMonthMultiple(
            snapshots: [saved], monthlyPlanUSD: [.claudeCode: 1], pricing: pricing, now: now, calendar: utc))
        XCTAssertEqual(savedMultiple, expected, accuracy: 1e-12)
    }

}

extension CacheReadHeadlineTests {
    func testCacheReadTotalsSurviveSavedSnapshotRoundTrip() throws {
        let day = utc.startOfDay(for: now)
        let snapshot = ProviderSnapshot(
            providerID: .cursor, displayName: "Grok Build", authStatus: .authenticated,
            todayUsage: .unavailable, weekUsage: .unavailable, dailyCacheReadTotals: [day: 42]
        )
        let decoded = try JSONDecoder().decode(ProviderSnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(decoded.dailyCacheReadTotals, [day: 42])
    }

    /// Review round 1: Burn's today and weekly leaderboard carry cache reads apart from the
    /// headline tokens, and the dollar value still prices them.
    func testBurnCarriesCacheReadsApartFromHeadline() throws {
        let fixture = BurnFixtures()
        let usage = TokenUsage(inputTokens: 1_000, cacheReadTokens: 50_000, confidence: .localParsed)
        let snapshot = ProviderSnapshot(
            providerID: .codex, displayName: "Codex", authStatus: .authenticated,
            todayUsage: usage, weekUsage: usage, lastSyncedAt: fixture.now,
            dailyTotals: [fixture.day(0): 1_000], dailyModelUsage: [fixture.day(0): ["test-model": usage]]
        )
        let burn = fixture.evaluate([snapshot]).snapshot
        XCTAssertEqual(burn.today.tokens, 1_000)
        XCTAssertEqual(burn.today.cacheReadTokens, 50_000)
        XCTAssertEqual(burn.leaderboard.first?.tokens, 1_000)
        XCTAssertEqual(burn.leaderboard.first?.cacheReadTokens, 50_000)
        XCTAssertEqual(try XCTUnwrap(burn.today.valueUSD), (1_000 * 1 + 50_000 * 0.1) / 1_000_000, accuracy: 1e-12)

        let card = ShareCardModel(snapshot: burn, calendar: fixture.calendar)
        XCTAssertEqual(card.weekTokens, 1_000)
        XCTAssertEqual(card.cacheReadLine, "+ \(TokenFormatter.format(50_000)) cache reads")
        XCTAssertTrue(card.lines(calendar: fixture.calendar).contains(try XCTUnwrap(card.cacheReadLine)))
    }

    /// Review round 1: a snapshot saved before #80 (day and hour totals with cache reads, no
    /// marker) loads with headline day totals, its cache reads moved apart, the unsplittable
    /// hours dropped until the next refresh, and the same month-to-date all-kind count.
    func testSnapshotSavedBeforeUpgradeLoadsHeadlineChartTotals() throws {
        let day = utc.startOfDay(for: now)
        let olderDay = try XCTUnwrap(utc.date(byAdding: .day, value: -2, to: day))
        let usage = TokenUsage(inputTokens: 100, outputTokens: 0, cacheReadTokens: 1_000,
                               cacheCreationTokens: 0, confidence: .localParsed)
        let legacy = ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude", authStatus: .authenticated,
            todayUsage: usage, weekUsage: usage, monthUsage: usage,
            dailyTotals: [olderDay: 2_000, day: 1_100], hourlyTotals: [day: 1_100],
            dailyModelUsage: [day: ["claude-sonnet-4-6": usage]]
        )
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        json.removeValue(forKey: "headlineExcludesCacheReads")
        let legacyData = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(ProviderSnapshot.self, from: legacyData)
        XCTAssertEqual(decoded.dailyTotals, [day: 100])
        XCTAssertEqual(decoded.dailyCacheReadTotals, [day: 1_000])
        XCTAssertNil(decoded.hourlyTotals)
        let month = try XCTUnwrap(utc.dateInterval(of: .month, for: now))
        XCTAssertEqual(UsageAnalytics.monthToDateAllTokens(decoded, month: month, now: now), 3_100)

        // A snapshot saved after #80 is read back untouched.
        let current = try JSONDecoder().decode(ProviderSnapshot.self, from: JSONEncoder().encode(legacy))
        XCTAssertEqual(current.dailyTotals, [olderDay: 2_000, day: 1_100])
        XCTAssertEqual(current.hourlyTotals, [day: 1_100])
        XCTAssertNil(current.dailyCacheReadTotals)
    }
}
