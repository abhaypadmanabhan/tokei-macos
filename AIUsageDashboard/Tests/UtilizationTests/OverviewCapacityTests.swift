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

    private func plan(_ provider: ProviderID, _ name: String) -> ProviderSnapshot {
        ProviderSnapshot(providerID: provider, displayName: name, authStatus: .authenticated,
                         quotaWindows: [QuotaWindow(providerID: provider, type: .weekly,
                                                    confidence: .unavailable, source: "test")],
                         todayUsage: .unavailable, weekUsage: .unavailable)
    }

    private func reading(_ provider: ProviderID, _ percent: Double, _ now: Date) -> QuotaSample {
        QuotaSample(providerID: provider, windowType: .weekly, bucketKey: "\(provider.rawValue)_weekly",
                    usedPercent: percent, used: percent, limit: 100,
                    resetAt: now.addingTimeInterval(100), sampledAt: now.addingTimeInterval(-100))
    }
}
