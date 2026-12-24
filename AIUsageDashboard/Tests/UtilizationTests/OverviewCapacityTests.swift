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
            "Fictional Claude: 90% of last 7 days used, 10% went unused",
            "Fictional Codex: 30% of last 7 days used, 70% went unused",
            "Fictional Cursor: not enough readings"
        ])
        XCTAssertEqual(result.total, "Total (2 of 3 plans): 60% of last 7 days used, 40% went unused")
        let unknown = OverviewCapacity(snapshots: snapshots, samples: [], now: now)
        XCTAssertEqual(unknown.total, "Total (0 of 3 plans): not enough readings")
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
