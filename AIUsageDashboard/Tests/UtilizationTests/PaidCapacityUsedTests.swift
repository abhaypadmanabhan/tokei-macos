import XCTest
@testable import AIUsageDashboardCore

final class PaidCapacityUsedTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    func testSnapshotNamesUnknownPlanWithoutInventingZero() throws {
        let snapshot = AgentSnapshotWriter.buildSnapshot(from: [plan(.codex)], generatedAt: now, quotaSamples: [])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: AgentSnapshot.makeEncoder().encode(snapshot)) as? [String: Any])
        let metric = try XCTUnwrap(json["paid_capacity_used"] as? [String: Any])
        XCTAssertTrue(metric["used_percent"] is NSNull)
        let windows = try XCTUnwrap(metric["windows"] as? [[String: Any]])
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(windows.first?["provider"] as? String, "codex")
        XCTAssertTrue(windows.first?["used_percent"] is NSNull)
    }

    func testExcludedProviderStillCountsInPaidCapacityUsed() {
        let snapshot = AgentSnapshotWriter.buildSnapshot(
            from: [plan(.codex), plan(.claudeCode)], generatedAt: now,
            quotaSamples: [reading(.codex, 30, age: 100), reading(.claudeCode, 90, age: 100)],
            excludedProviders: [.claudeCode]
        )
        XCTAssertEqual(snapshot.paidCapacityUsed?.usedPercent, 60)
    }

    func testEqualPlanWeightAndLatestReadingPerPeriod() throws {
        let metric = PaidCapacityUsed.calculate(snapshots: [plan(.codex), plan(.claudeCode)], samples: [
            reading(.codex, 5, age: 500), reading(.codex, 30, age: 100),
            reading(.claudeCode, 90, age: 100)
        ], now: now)
        XCTAssertEqual(try XCTUnwrap(metric.usedPercent), 60, accuracy: 0.001)
        XCTAssertEqual(metric.windows.map { $0.readings.count }, [1, 1])
    }

    func testResetJitterCountsOneWindowAtItsLatestReading() throws {
        let metric = PaidCapacityUsed.calculate(snapshots: [plan(.codex)], samples: [
            reading(.codex, 10, age: 300, resetIn: 100),
            reading(.codex, 50, age: 200, resetIn: 101),
            reading(.codex, 95, age: 100, resetIn: 102)
        ], now: now)
        XCTAssertEqual(metric.usedPercent, 95)
        XCTAssertEqual(metric.windows.first?.readings.count, 1)
    }

    func testMergeResetEstimatesBeforeFilteringPreResetSamples() {
        let metric = PaidCapacityUsed.calculate(snapshots: [plan(.codex)], samples: [
            reading(.codex, 10, age: 300, resetIn: -100),
            reading(.codex, 95, age: 100.5, resetIn: -101)
        ], now: now)
        XCTAssertEqual(metric.usedPercent, 95)
        XCTAssertEqual(metric.windows.first?.readings.count, 1)
    }

    func testResetMidweekCountsBothPeriodsWithoutGivingPlanExtraWeight() throws {
        let metric = PaidCapacityUsed.calculate(snapshots: [plan(.codex), plan(.claudeCode)], samples: [
            reading(.codex, 10, age: 200_000, resetIn: -86_400),
            reading(.codex, 30, age: 100_000, resetIn: -86_400),
            reading(.codex, 90, age: 100), reading(.claudeCode, 30, age: 100)
        ], now: now)
        XCTAssertEqual(try XCTUnwrap(metric.usedPercent), 45, accuracy: 0.001)
        let codex = try XCTUnwrap(metric.windows.first { $0.provider == "codex" })
        XCTAssertEqual(codex.readings.map(\.usedPercent), [30, 90])
    }

    func testOldFutureAndAfterResetReadingsAreIgnored() {
        let metric = PaidCapacityUsed.calculate(snapshots: [plan(.codex)], samples: [
            reading(.codex, 10, age: 604_801), reading(.codex, 90, age: -1),
            reading(.codex, 20, age: 100, resetIn: -200)
        ], now: now)
        XCTAssertNil(metric.usedPercent)
        XCTAssertNil(metric.windows.first?.usedPercent)
    }

    func testQuotaLessProviderIsNamedAndExcluded() {
        let tokensOnly = ProviderSnapshot(providerID: .cline, displayName: "Cline", authStatus: .authenticated,
                                          todayUsage: .unavailable, weekUsage: .unavailable)
        let metric = PaidCapacityUsed.calculate(snapshots: [plan(.codex), tokensOnly],
                                                samples: [reading(.codex, 30, age: 100)], now: now)
        XCTAssertEqual(metric.usedPercent, 30)
        XCTAssertEqual(metric.excluded, ["cline:1"])
    }

    func testWindowsDoNotGiveAPlanMoreWeightAndAccountsDoNotShareHistory() throws {
        let weekly = QuotaWindow(providerID: .codex, type: .weekly, confidence: .providerReported, source: "test")
        let daily = QuotaWindow(providerID: .codex, type: .daily, confidence: .providerReported, source: "test")
        let accounts = [
            ProviderAccountUsage(id: "a", accountID: "codex:a", label: "A",
                                 quotaWindows: [weekly, daily], todayUsage: .unavailable),
            ProviderAccountUsage(id: "b", accountID: "codex:b", label: "B",
                                 quotaWindows: [weekly], todayUsage: .unavailable),
            ProviderAccountUsage(id: "unknown", label: "Unknown",
                                 quotaWindows: [weekly], todayUsage: .unavailable)
        ]
        let snapshot = ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
                                        todayUsage: .unavailable, weekUsage: .unavailable, accounts: accounts)
        func sample(_ account: String?, _ type: QuotaWindowType, _ used: Double) -> QuotaSample {
            QuotaSample(providerID: .codex, accountID: account, windowType: type, bucketKey: "codex_\(type.rawValue)",
                        usedPercent: used, used: used, limit: 100, resetAt: now.addingTimeInterval(100), sampledAt: now)
        }
        let metric = PaidCapacityUsed.calculate(snapshots: [snapshot], samples: [
            sample("codex:a", .weekly, 20), sample("codex:a", .daily, 40), sample("codex:b", .weekly, 90),
            sample(nil, .weekly, 100), sample("codex:removed", .weekly, 100)
        ], now: now)
        XCTAssertEqual(metric.usedPercent, 60)
        XCTAssertEqual(metric.windows.count, 4)
        XCTAssertNil(metric.windows.last?.usedPercent)
    }

    func testUnusedPlanDollarsAndIncompleteCoverage() {
        let snapshots = [plan(.codex), plan(.claudeCode)]
        let samples = [reading(.codex, 30, age: 100), reading(.claudeCode, 90, age: 100)]
        XCTAssertEqual(PaidCapacityUsed.unusedDollarsSentence(
            snapshots: snapshots, samples: samples, monthlyUSD: [.codex: 20, .claudeCode: 100], now: now),
            "Last week: $6 of your paid plans went unused")
        XCTAssertEqual(PaidCapacityUsed.unusedDollarsSentence(
            snapshots: snapshots, samples: samples, monthlyUSD: [.codex: 20], now: now),
            "Last week: $3 of priced plans went unused")
        XCTAssertEqual(PaidCapacityUsed.unusedDollarsSentence(
            snapshots: snapshots, samples: [samples[0]], monthlyUSD: [.codex: 20, .claudeCode: 100], now: now),
            "Last week: $3 of priced plans went unused")
        XCTAssertNil(PaidCapacityUsed.unusedDollarsSentence(
            snapshots: snapshots, samples: samples, monthlyUSD: [:], now: now))
        XCTAssertNil(PaidCapacityUsed.unusedDollarsSentence(
            snapshots: [plan(.codex)], samples: [reading(.codex, 90, age: 100)],
            monthlyUSD: [.codex: 20], now: now))
    }

    func testSubDollarContributionsStillCountInTotal() throws {
        let snapshots = [plan(.codex), plan(.claudeCode)]
        let samples = [reading(.codex, 0, age: 100), reading(.claudeCode, 0, age: 100)]
        let prices: [ProviderID: Double] = [.codex: 3, .claudeCode: 3]
        let metric = PaidCapacityUsed.calculate(snapshots: snapshots, samples: samples, now: now)
        let dollars = PaidCapacityUsed.unusedDollarsByPlan(in: metric, monthlyUSD: prices)
        XCTAssertEqual(try XCTUnwrap(dollars["codex:1"]), 0.7, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(dollars["claude_code:1"]), 0.7, accuracy: 0.0001)
        XCTAssertEqual(PaidCapacityUsed.unusedDollarsSentence(
            snapshots: snapshots, samples: samples, monthlyUSD: prices, now: now),
            "Last week: $1 of your paid plans went unused")
    }

    private func reading(_ provider: ProviderID, _ used: Double, age: TimeInterval,
                         resetIn: TimeInterval = 86_400) -> QuotaSample {
        QuotaSample(providerID: provider, windowType: .weekly,
                    bucketKey: "\(provider.rawValue)_weekly", usedPercent: used, used: used, limit: 100,
                    resetAt: now.addingTimeInterval(resetIn), sampledAt: now.addingTimeInterval(-age))
    }

    private func plan(_ provider: ProviderID) -> ProviderSnapshot {
        ProviderSnapshot(providerID: provider, displayName: provider.rawValue, authStatus: .authenticated,
                         quotaWindows: [QuotaWindow(providerID: provider, type: .weekly,
                                                    confidence: .unavailable, source: "test")],
                         todayUsage: .unavailable, weekUsage: .unavailable)
    }
}
