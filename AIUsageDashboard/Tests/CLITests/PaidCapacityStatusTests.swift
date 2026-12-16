import XCTest
@testable import AIUsageDashboardCore

final class PaidCapacityStatusTests: XCTestCase {
    func testStoredReadingsReachActualStatusJSONAndText() throws {
        let now = Date()
        let providers: [ProviderID] = [.codex, .claudeCode]
        let snapshots = providers.map { id in
            ProviderSnapshot(providerID: id, displayName: id.rawValue, authStatus: .authenticated,
                             quotaWindows: [QuotaWindow(providerID: id, type: .weekly,
                                                        confidence: .providerReported, source: "fixture")],
                             todayUsage: .unavailable, weekUsage: .unavailable)
        }
        let samples = zip(providers, [30.0, 90.0]).map { id, used in
            QuotaSample(providerID: id, windowType: .weekly, bucketKey: "\(id.rawValue)_weekly",
                        usedPercent: used, used: used, limit: 100,
                        resetAt: now.addingTimeInterval(86_400), sampledAt: now)
        }
        // Expiring a recommendation must not discard the historical capacity field.
        let snapshot = AgentSnapshotWriter.buildSnapshot(from: snapshots, generatedAt: now, quotaSamples: samples)
        let json = try ReviewCLIProbe.run(["status", "--json"], snapshot: snapshot)
        XCTAssertEqual(json.status, 0)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.text.utf8)) as? [String: Any])
        let metric = try XCTUnwrap(object["paid_capacity_used"] as? [String: Any])
        XCTAssertEqual(metric["used_percent"] as? Double, 60)
        let windows = try XCTUnwrap(metric["windows"] as? [[String: Any]])
        XCTAssertEqual(windows.count, 2)
        XCTAssertEqual((windows[0]["readings"] as? [Any])?.count, 1)
        let text = try ReviewCLIProbe.run(["status"], snapshot: snapshot)
        XCTAssertEqual(text.status, 0)
        XCTAssertTrue(text.text.contains("Paid plans used this week: 60%"))
    }

    func testLegacySnapshotHasNullCapacityAndUnavailableExit() throws {
        let snapshot = AgentSnapshot(generatedAt: Date(), providers: [], aggregateUtilizationPercent: nil, recommendation: nil)
        let output = try ReviewCLIProbe.run(["status", "--json"], snapshot: snapshot)
        XCTAssertEqual(output.status, 69)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.text.utf8)) as? [String: Any])
        XCTAssertTrue((object["paid_capacity_used"] as? [String: Any])?["used_percent"] is NSNull)
        XCTAssertTrue(try ReviewCLIProbe.run(["status"], snapshot: snapshot).text.contains("Paid plans used this week: unknown"))
    }
}
