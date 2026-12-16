import XCTest
@testable import AIUsageDashboardCore

final class PaidCapacityUsedTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    func testSnapshotNamesUnknownPlanWithoutInventingZero() throws {
        let snapshot = AgentSnapshotWriter.buildSnapshot(from: [plan(.codex)], generatedAt: now)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: AgentSnapshot.makeEncoder().encode(snapshot)) as? [String: Any])
        let metric = try XCTUnwrap(json["paid_capacity_used"] as? [String: Any])
        XCTAssertTrue(metric["used_percent"] is NSNull)
        let windows = try XCTUnwrap(metric["windows"] as? [[String: Any]])
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(windows.first?["provider"] as? String, "codex")
        XCTAssertTrue(windows.first?["used_percent"] is NSNull)
    }

    private func plan(_ provider: ProviderID) -> ProviderSnapshot {
        ProviderSnapshot(providerID: provider, displayName: provider.rawValue, authStatus: .authenticated,
                         quotaWindows: [QuotaWindow(providerID: provider, type: .weekly,
                                                    confidence: .unavailable, source: "test")],
                         todayUsage: .unavailable, weekUsage: .unavailable)
    }
}
