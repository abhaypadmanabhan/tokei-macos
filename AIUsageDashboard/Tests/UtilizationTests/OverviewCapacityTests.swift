import XCTest
@testable import AIUsageDashboardCore

final class OverviewCapacityTests: XCTestCase {
    func testPlanLinesTotalAndMissingHistory() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let snapshots = [plan(.codex, "Fictional Codex"), plan(.claudeCode, "Fictional Claude"),
                         plan(.cursor, "Fictional Cursor")]
        let samples = [reading(.codex, 30, now), reading(.claudeCode, 90, now)]
        let result = OverviewCapacity(snapshots: snapshots, samples: samples, now: now)
        XCTAssertEqual(result.rows.map(\.text), [
            "Fictional Codex: 30% of last 7 days used, 70% went unused",
            "Fictional Claude: 90% of last 7 days used, 10% went unused",
            "Fictional Cursor: not enough readings"
        ])
        XCTAssertEqual(result.total, "Total (2 of 3 plans): 60% of last 7 days used, 40% went unused")
        let unknown = OverviewCapacity(snapshots: snapshots, samples: [], now: now)
        XCTAssertEqual(unknown.total, "Total (0 of 3 plans): not enough readings")
    }

    func testTiesUseDisplayNameAndMissingReadingsGoLast() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let snapshots = [plan(.claudeCode, "Zulu"), plan(.codex, "Alpha"), plan(.cursor, "Aardvark")]
        let result = OverviewCapacity(snapshots: snapshots,
            samples: [reading(.claudeCode, 40, now), reading(.codex, 40, now)], now: now)
        XCTAssertEqual(result.rows.map(\.providerName), ["Alpha", "Zulu", "Aardvark"])
        let reversed = OverviewCapacity(snapshots: Array(snapshots.reversed()),
            samples: [reading(.codex, 40, now), reading(.claudeCode, 40, now)], now: now)
        XCTAssertEqual(result.rows, reversed.rows)
    }

    func testOrderUsesUnroundedUsageAndObservedFullyUsedPlanPrecedesUnknown() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let snapshots = [plan(.claudeCode, "Alpha"), plan(.codex, "Zulu"),
                         plan(.cursor, "Beta"), plan(.gemini, "Unknown")]
        let result = OverviewCapacity(snapshots: snapshots,
            samples: [reading(.claudeCode, 30.4, now), reading(.codex, 30.1, now), reading(.cursor, 100, now)],
            now: now)
        XCTAssertEqual(result.rows.map(\.providerName), ["Zulu", "Alpha", "Beta", "Unknown"])
        let duplicateNames = OverviewCapacity(snapshots: [plan(.codex, "Same"), plan(.claudeCode, "Same")],
            samples: [reading(.codex, 40, now), reading(.claudeCode, 40, now)], now: now)
        XCTAssertEqual(duplicateNames.rows.map(\.id), ["claude_code:1", "codex:1"])
    }

    func testRecoveryUsesReadingStateAndExistingSetting() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        for provider in [ProviderID.claudeCode, .codex] {
            let missing = OverviewCapacity(snapshots: [plan(provider, "Demo")], samples: [], now: now).rows[0]
            XCTAssertTrue(missing.hasNoReadings)
            XCTAssertEqual(missing.waitingText, "Demo: No readings yet. They arrive as you use it.")
            XCTAssertEqual(missing.providerID, provider)
            XCTAssertEqual(missing.recoveryLabel(usageEnabled: false),
                           provider == .claudeCode ? "Turn on plan usage" : "Turn on live quota")
            XCTAssertNil(missing.recoveryLabel(usageEnabled: true))
            XCTAssertNil(missing.recoveryLabel(usageEnabled: nil))
            let observed = OverviewCapacity(snapshots: [plan(provider, "Demo")],
                                            samples: [reading(provider, 30, now)], now: now)
            XCTAssertFalse(observed.rows[0].hasNoReadings)
            XCTAssertNil(observed.rows[0].waitingText)
            XCTAssertNil(observed.rows[0].recoveryLabel(usageEnabled: false))
            XCTAssertEqual(observed.total, "Total: 30% of last 7 days used, 70% went unused")
        }
    }

    func testPricedRowsUseSevenDayCostAndOmitMissingOrInvalidPrices() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let snapshots = [plan(.codex, "Codex"), plan(.claudeCode, "Claude")]
        let samples = [reading(.codex, 38, now), reading(.claudeCode, 50, now)]
        let priced = OverviewCapacity(snapshots: snapshots, samples: samples, monthlyUSD: [.codex: 200], now: now)
        XCTAssertEqual(priced.rows.map(\.text), [
            "Codex: 38% of last 7 days used, 62% went unused, about $29",
            "Claude: 50% of last 7 days used, 50% went unused"
        ])
        for price in [0, -20, Double.nan, Double.infinity] {
            let result = OverviewCapacity(snapshots: snapshots, samples: samples,
                                          monthlyUSD: [.codex: price], now: now)
            XCTAssertFalse(result.rows.contains { $0.text.contains("$") })
        }
    }

    func testDollarThresholdPrecedesRoundingAndUnknownReadingsKeepRecovery() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        for (price, suffix) in [(4.0, ""), (30.0 / 7, ", about $1")] {
            let result = OverviewCapacity(snapshots: [plan(.codex, "Codex"), plan(.claudeCode, "Claude")],
                samples: [reading(.codex, 0, now)], monthlyUSD: [.codex: price, .claudeCode: 200], now: now)
            XCTAssertEqual(result.rows[0].text, "Codex: 0% of last 7 days used, 100% went unused" + suffix)
            XCTAssertEqual(result.rows[1].text, "Claude: not enough readings")
            XCTAssertEqual(result.rows[1].recoveryLabel(usageEnabled: false), "Turn on plan usage")
        }
    }

    func testTwoAccountCostsAverageWindowsOnceAndAddToTotalWithinRounding() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let weekly = QuotaWindow(providerID: .codex, type: .weekly, confidence: .unavailable, source: "test")
        let daily = QuotaWindow(providerID: .codex, type: .daily, confidence: .unavailable, source: "test")
        let accounts = [
            ProviderAccountUsage(id: "a", accountID: "codex:a", label: "A",
                                 quotaWindows: [weekly, daily], todayUsage: .unavailable),
            ProviderAccountUsage(id: "b", accountID: "codex:b", label: "B",
                                 quotaWindows: [weekly], todayUsage: .unavailable)
        ]
        let codex = ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
                                    todayUsage: .unavailable, weekUsage: .unavailable, accounts: accounts)
        let snapshots = [codex, plan(.claudeCode, "Claude")]
        let samples = [reading(.codex, 20, now, account: "codex:a"),
                       reading(.codex, 40, now, account: "codex:a", window: .daily),
                       reading(.codex, 90, now, account: "codex:b"), reading(.claudeCode, 50, now)]
        let prices: [ProviderID: Double] = [.codex: 120, .claudeCode: 20]
        let result = OverviewCapacity(snapshots: snapshots, samples: samples, monthlyUSD: prices, now: now)
        XCTAssertEqual(result.rows.map(\.text), [
            "Codex plan 1: 30% of last 7 days used, 70% went unused, about $20",
            "Claude: 50% of last 7 days used, 50% went unused, about $2",
            "Codex plan 2: 90% of last 7 days used, 10% went unused, about $3"
        ])
        let metric = PaidCapacityUsed.calculate(snapshots: snapshots, samples: samples, now: now)
        let costs = PaidCapacityUsed.unusedDollarsByPlan(in: metric, monthlyUSD: prices)
        XCTAssertEqual(try XCTUnwrap(costs["codex:1"]), 19.6, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(costs["codex:2"]), 2.8, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(costs["claude_code:1"]), 7.0 / 3, accuracy: 0.0001)
        XCTAssertEqual(PaidCapacityUsed.unusedDollarsSentence(
            snapshots: snapshots, samples: samples, monthlyUSD: prices, now: now),
            "Last week: $25 of your paid plans went unused")
        let displayedRowSum = try result.rows.reduce(0.0) { sum, row in
            let amount = try XCTUnwrap(row.text.split(separator: "$").last)
            return sum + (try XCTUnwrap(Double(amount)))
        }
        XCTAssertEqual(displayedRowSum, 25, accuracy: Double(result.rows.count) / 2 + 0.5)
    }

    func testWeekComparisonUpDownSameAndMissing() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let before = now.addingTimeInterval(-8 * 86_400)
        for (current, expected) in [(41.0, "Up from 34% the week before"),
                                    (20.0, "Down from 34% the week before"),
                                    (34.4, "Same as the week before")] {
            let result = OverviewCapacity(snapshots: [plan(.codex, "Codex")],
                samples: [reading(.codex, current, now), reading(.codex, 34, before)], now: now)
            XCTAssertEqual(result.comparison, expected)
        }
        let smallChange = OverviewCapacity(snapshots: [plan(.codex, "Codex")],
            samples: [reading(.codex, 34.6, now), reading(.codex, 34.4, before)], now: now)
        XCTAssertEqual(smallChange.comparison, "Same as the week before")
        XCTAssertNil(OverviewCapacity(snapshots: [plan(.codex, "Codex")],
            samples: [reading(.codex, 41, now)], now: now).comparison)
    }

    func testOneWeekOnlyPlansDoNotMoveComparison() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let before = now.addingTimeInterval(-8 * 86_400)
        let result = OverviewCapacity(snapshots: [plan(.codex, "Codex"), plan(.cursor, "Cursor"),
                                                  plan(.claudeCode, "Claude")],
            samples: [reading(.codex, 41, now), reading(.codex, 34, before),
                      reading(.cursor, 99, now), reading(.claudeCode, 1, before)], now: now)
        XCTAssertEqual(result.comparison, "On the plans measured both weeks: 41%, up from 34%")
    }

    func testOnlyWindowsMeasuredBothWeeksCount() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let before = now.addingTimeInterval(-8 * 86_400)
        let snapshot = ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
            quotaWindows: [QuotaWindow(providerID: .codex, type: .weekly, confidence: .unavailable, source: "test"),
                           QuotaWindow(providerID: .codex, type: .fiveHour, confidence: .unavailable, source: "test")],
            todayUsage: .unavailable, weekUsage: .unavailable)
        let extra = QuotaSample(providerID: .codex, windowType: .fiveHour,
                               bucketKey: "codex_\(QuotaWindowType.fiveHour.rawValue)",
                               usedPercent: 99, used: 99, limit: 100, resetAt: now.addingTimeInterval(100),
                               sampledAt: now.addingTimeInterval(-100))
        let result = OverviewCapacity(snapshots: [snapshot],
            samples: [reading(.codex, 41, now), reading(.codex, 34, before), extra], now: now)
        XCTAssertEqual(result.comparison, "On the plans measured both weeks: 41%, up from 34%")
    }

    func testFourFullWeeksOldestFirstAndNewestEqualsTotal() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let snapshots = [plan(.codex, "Codex")]
        let samples = (0..<4).map { offset in
            reading(.codex, Double(80 - offset * 20),
                    now.addingTimeInterval(-Double(offset) * PaidCapacityUsed.lookback))
        }
        let result = OverviewCapacity(snapshots: snapshots, samples: samples, now: now)
        XCTAssertEqual(result.weeks.map(\.usedPercent), [20, 40, 60, 80])
        XCTAssertEqual(result.weeks.map(\.label),
                       ["22–28 days ago", "15–21 days ago", "8–14 days ago", "Last 7 days"])
        XCTAssertTrue(result.weeks.allSatisfy { $0.coverage == nil })
        let newest = try XCTUnwrap(result.weeks.last)
        XCTAssertEqual(newest.usedPercent,
                       PaidCapacityUsed.calculate(snapshots: snapshots, samples: samples, now: now).usedPercent)
        XCTAssertEqual(newest.value, "80%")
        XCTAssertEqual(result.total, "Total: 80% of last 7 days used, 20% went unused")
    }

    func testGapWeekIsNoReadingsAndMeasuredZeroIsStillMeasured() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let samples = [reading(.codex, 0, now),
                       reading(.codex, 40, now.addingTimeInterval(-2 * PaidCapacityUsed.lookback))]
        let result = OverviewCapacity(snapshots: [plan(.codex, "Codex")], samples: samples, now: now)
        XCTAssertEqual(result.weeks.map(\.usedPercent), [nil, 40, nil, 0])
        XCTAssertEqual(result.weeks.map(\.value), ["no readings", "40%", "no readings", "0%"])
        XCTAssertEqual(result.weeks.map(\.coverage),
                       ["0 of 1 plans", "1 of 1 plans", "0 of 1 plans", "1 of 1 plans"])
    }

    func testFewerThanTwoMeasuredWeeksHidesHistory() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        for samples in [[], [reading(.codex, 30, now)],
                        [reading(.codex, 30, now.addingTimeInterval(-2 * PaidCapacityUsed.lookback))]] {
            XCTAssertTrue(OverviewCapacity(snapshots: [plan(.codex, "Codex")],
                                            samples: samples, now: now).weeks.isEmpty)
        }
    }

    func testPlanAddedMidMonthDisclosesWeeklyCoverage() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let samples = (0..<4).flatMap { offset -> [QuotaSample] in
            let end = now.addingTimeInterval(-Double(offset) * PaidCapacityUsed.lookback)
            return [reading(.codex, 20, end)] + (offset < 2 ? [reading(.cursor, 80, end)] : [])
        }
        let result = OverviewCapacity(snapshots: [plan(.codex, "Codex"), plan(.cursor, "Cursor")],
                                      samples: samples, now: now)
        XCTAssertEqual(result.weeks.map(\.usedPercent), [20, 20, 50, 50])
        XCTAssertEqual(result.weeks.map(\.coverage),
                       ["1 of 2 plans", "1 of 2 plans", "2 of 2 plans", "2 of 2 plans"])
    }

    func testDifferentPlansWithSameCountStillDiscloseCoverage() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let result = OverviewCapacity(snapshots: [plan(.codex, "Codex"), plan(.cursor, "Cursor")],
            samples: [reading(.codex, 20, now),
                      reading(.cursor, 80, now.addingTimeInterval(-PaidCapacityUsed.lookback))], now: now)
        XCTAssertEqual(result.weeks.suffix(2).map(\.coverage), ["1 of 2 plans", "1 of 2 plans"])
    }

    func testBoundaryReadingOnlyBelongsToNewerWeek() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let boundary = now.addingTimeInterval(-PaidCapacityUsed.lookback)
        let exact = QuotaSample(providerID: .codex, windowType: .weekly, bucketKey: "codex_weekly",
                                usedPercent: 80, used: 80, limit: 100,
                                resetAt: now.addingTimeInterval(100), sampledAt: boundary)
        let result = OverviewCapacity(snapshots: [plan(.codex, "Codex")],
            samples: [exact, reading(.codex, 20, boundary)], now: now)
        XCTAssertEqual(result.weeks.map(\.usedPercent), [nil, nil, 20, 80])
    }

    private func plan(_ provider: ProviderID, _ name: String) -> ProviderSnapshot {
        ProviderSnapshot(providerID: provider, displayName: name, authStatus: .authenticated,
                         quotaWindows: [QuotaWindow(providerID: provider, type: .weekly,
                                                    confidence: .unavailable, source: "test")],
                         todayUsage: .unavailable, weekUsage: .unavailable)
    }

    private func reading(_ provider: ProviderID, _ percent: Double, _ now: Date,
                         account: String? = nil, window: QuotaWindowType = .weekly) -> QuotaSample {
        QuotaSample(providerID: provider, accountID: account, windowType: window,
                    bucketKey: "\(provider.rawValue)_\(window.rawValue)",
                    usedPercent: percent, used: percent, limit: 100,
                    resetAt: now.addingTimeInterval(100), sampledAt: now.addingTimeInterval(-100))
    }
}

extension OverviewCapacityTests {
    func testLowUseResultCarriesProviderWithoutParsingSentence() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let result = OverviewCapacity(snapshots: [plan(.codex, "Not a provider name")],
            samples: lowReadings(.codex, [10, 10, 10, 10], now), now: now)
        // Keep this regression executable against dev, which has only the sentence.
        let notice = Mirror(reflecting: result).children.first { $0.label == "lowUseNotice" }
        let value = notice.flatMap { Mirror(reflecting: $0.value).children.first?.value }
        let provider = value.flatMap {
            Mirror(reflecting: $0).children.first { $0.label == "providerID" }?.value as? ProviderID
        }
        XCTAssertEqual(provider, .codex)
    }

    func testFourLowWeeksShowMonthlyCostFact() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let samples = (0..<4).map { offset in
            reading(.codex, Double(offset * 5), now.addingTimeInterval(-Double(offset) * PaidCapacityUsed.lookback))
        }
        let result = OverviewCapacity(snapshots: [plan(.codex, "Codex")], samples: samples,
                                      monthlyUSD: [.codex: 39], now: now)
        // Reflection keeps this regression executable against dev before the sentence exists.
        let sentence = Mirror(reflecting: result).children.first { $0.label == "lowUseSentence" }?.value as? String
        XCTAssertEqual(sentence, "Codex: under 20% used in each of the last 4 weeks. It costs $39 a month.")
    }

    func testLowUseRequiresEveryWeekStrictlyBelowTwenty() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        for exceptionalWeek in 0..<4 {
            let samples = lowReadings(.codex, [10, 10, 10, 10], now)
            let high = lowReadings(.codex, (0..<4).map { $0 == exceptionalWeek ? 20 : 10 }, now)
            for input in [high, samples.enumerated().filter { $0.offset != exceptionalWeek }.map(\.element)] {
                XCTAssertNil(OverviewCapacity(snapshots: [plan(.codex, "Codex")], samples: input,
                                              now: now).lowUseSentence)
            }
        }
        XCTAssertNotNil(OverviewCapacity(snapshots: [plan(.codex, "Codex")],
            samples: lowReadings(.codex, [19.99, 0, 10, 15], now), now: now).lowUseSentence)
    }

    func testLowUseChoosesHighestPriceThenLowestFourWeekUse() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let snapshots = [plan(.codex, "Codex"), plan(.cursor, "Cursor")]
        let samples = lowReadings(.codex, [1, 1, 1, 19], now) + lowReadings(.cursor, [10, 10, 10, 0], now)
        let priced = OverviewCapacity(snapshots: snapshots, samples: samples,
                                      monthlyUSD: [.codex: 20, .cursor: 39], now: now)
        XCTAssertEqual(priced.lowUseSentence,
                       "Cursor: under 20% used in each of the last 4 weeks. It costs $39 a month.")
        let tied = OverviewCapacity(snapshots: snapshots, samples: samples,
                                    monthlyUSD: [.codex: 39, .cursor: 39], now: now)
        XCTAssertEqual(tied.lowUseSentence,
                       "Codex: under 20% used in each of the last 4 weeks. It costs $39 a month.")
    }

    func testLowUseWithoutValidPriceStatesOnlyTheFact() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        for price in [nil, 0, -1, Double.nan, Double.infinity] as [Double?] {
            let result = OverviewCapacity(snapshots: [plan(.codex, "Codex")],
                samples: lowReadings(.codex, [0, 0, 0, 0], now),
                monthlyUSD: price.map { [.codex: $0] } ?? [:], now: now)
            XCTAssertEqual(result.lowUseSentence, "Codex: under 20% used in each of the last 4 weeks.")
        }
    }

    func testLowUseOmitsRoutingExcludedPlans() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let snapshots = [plan(.codex, "Codex"), plan(.cursor, "Cursor")]
        let samples = lowReadings(.codex, [0, 0, 0, 0], now) + lowReadings(.cursor, [10, 10, 10, 10], now)
        let result = OverviewCapacity(snapshots: snapshots, samples: samples,
            monthlyUSD: [.codex: 200, .cursor: 39], excludedProviders: [.codex], now: now)
        XCTAssertEqual(result.lowUseSentence,
                       "Cursor: under 20% used in each of the last 4 weeks. It costs $39 a month.")
        XCTAssertNil(OverviewCapacity(snapshots: snapshots, samples: samples,
            excludedProviders: [.codex, .cursor], now: now).lowUseSentence)
    }

    func testLowUseSharedPoolUsesTheExistingCanonicalOwnerOnce() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let snapshots = [ProviderID.cursor, .grok].map { provider in
            ProviderSnapshot(providerID: provider, displayName: provider == .grok ? "Grok" : "Cursor",
                authStatus: .authenticated, quotaWindows: [
                    QuotaWindow(providerID: provider, type: .weekly, used: 10, limit: 100,
                                resetAt: now.addingTimeInterval(100), confidence: .providerReported,
                                source: "test", bucketKey: SharedQuotaPool.superGrokBucketKey, observedAt: now)
                ], todayUsage: .unavailable, weekUsage: .unavailable)
        }
        let samples = [ProviderID.cursor, .grok].flatMap { provider in
            (0..<4).map { offset in
                let end = now.addingTimeInterval(-Double(offset) * PaidCapacityUsed.lookback)
                return QuotaSample(providerID: provider, windowType: .weekly,
                    bucketKey: SharedQuotaPool.superGrokBucketKey, usedPercent: 10, used: 10, limit: 100,
                    resetAt: end.addingTimeInterval(100), sampledAt: end.addingTimeInterval(-100))
            }
        }
        let result = OverviewCapacity(snapshots: SharedQuotaPool.deduplicated(snapshots, now: now),
            samples: samples, monthlyUSD: [.cursor: 200, .grok: 30], now: now)
        XCTAssertEqual(result.rows.count, 1)
        XCTAssertEqual(result.lowUseSentence,
                       "Grok: under 20% used in each of the last 4 weeks. It costs $30 a month.")
    }

    func testLowUsePlanPageAndSpokenAction() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let result = OverviewCapacity(snapshots: [plan(.codex, "Codex")],
            samples: lowReadings(.codex, [10, 10, 10, 10], now), now: now)
        let notice = try XCTUnwrap(result.lowUseNotice)
        XCTAssertEqual(notice.providerID, .codex)
        XCTAssertEqual(notice.sentence, result.lowUseSentence)
        XCTAssertEqual(notice.managePlanURL?.absoluteString, "https://chatgpt.com/#settings/Billing")
        XCTAssertEqual(notice.managePlanAccessibilityLabel, "Manage Codex plan")
    }

    func testUnconfirmedPlanPageKeepsFactWithoutActionOrFallback() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let result = OverviewCapacity(snapshots: [plan(.codex, "Codex"), plan(.cursor, "Cursor")],
            samples: lowReadings(.codex, [10, 10, 10, 10], now) + lowReadings(.cursor, [0, 0, 0, 0], now),
            monthlyUSD: [.codex: 20, .cursor: 200], now: now)
        let notice = try XCTUnwrap(result.lowUseNotice)
        XCTAssertEqual(notice.providerID, .cursor)
        XCTAssertEqual(notice.sentence, "Cursor: under 20% used in each of the last 4 weeks. It costs $200 a month.")
        XCTAssertNil(notice.managePlanURL)
    }

    func testNoLowUsePlanHasNoNoticeOrAction() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        for samples in [[], lowReadings(.codex, [10, 20, 10, 10], now)] {
            let result = OverviewCapacity(snapshots: [plan(.codex, "Codex")], samples: samples, now: now)
            XCTAssertNil(result.lowUseNotice)
        }
    }

    func testEveryPlanPageUsesHTTPSAndFixedProviderHostWithoutAccountData() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let allowedHosts: Set<String> = ["chatgpt.com", "claude.ai"]
        var mapped: Set<ProviderID> = []
        for provider in ProviderID.allCases {
            let result = OverviewCapacity(snapshots: [plan(provider, "Private account label")],
                samples: lowReadings(provider, [10, 10, 10, 10], now), now: now)
            let notice = try XCTUnwrap(result.lowUseNotice)
            guard let url = notice.managePlanURL else { continue }
            mapped.insert(provider)
            XCTAssertEqual(url.scheme, "https")
            XCTAssertTrue(allowedHosts.contains(try XCTUnwrap(url.host)))
            XCTAssertNil(url.query)
            XCTAssertNil(url.user)
            XCTAssertNil(url.password)
            XCTAssertNil(url.port)
            XCTAssertFalse(url.absoluteString.contains("Private"))
            if provider == .claudeCode {
                XCTAssertEqual(url.absoluteString, "https://claude.ai/settings/billing")
            }
        }
        XCTAssertEqual(mapped, [.codex, .claudeCode])
    }

    private func lowReadings(_ provider: ProviderID, _ percentages: [Double], _ now: Date) -> [QuotaSample] {
        percentages.enumerated().map { offset, percent in
            reading(provider, percent, now.addingTimeInterval(-Double(offset) * PaidCapacityUsed.lookback))
        }
    }

}
