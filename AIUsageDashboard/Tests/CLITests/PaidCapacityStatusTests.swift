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

    @MainActor
    func testDemoFixtureStoredSnapshotThroughDebugHelper() async throws {
        let now = Date()
        let snapshots = DemoFixture.snapshots(now: now)
        let directory = try CLITestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let series = QuotaSeriesStore(now: { now }, directory: directory)
        await series.append(from: snapshots)
        let samples = await series.allSamples()
        let writer = AgentSnapshotWriter(directory: directory)
        let written = await writer.write(from: snapshots, generatedAt: now, quotaSamples: samples)
        XCTAssertTrue(written)
        let saved = try AgentSnapshot.makeDecoder().decode(
            AgentSnapshot.self, from: Data(contentsOf: directory.appendingPathComponent(AgentSnapshot.defaultFileName)))
        let text = try ReviewCLIProbe.run(["status"], snapshot: saved)
        let json = try ReviewCLIProbe.run(["status", "--json"], snapshot: saved)
        XCTAssertEqual(text.status, 0)
        XCTAssertEqual(json.status, 0)
        XCTAssertTrue(text.text.contains("Paid plans used this week: 42%"))
        for (name, output) in [("demo-status-terminal", "$ tokei status\n" + text.text),
                               ("demo-status-json", "$ tokei status --json\n" + json.text)] {
            let attachment = XCTAttachment(string: output)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testMissingAndCorruptSnapshotsKeepNullJSONAndDistinctDiagnostics() throws {
        let missing = try ReviewCLIProbe.run(["status", "--json"])
        let corrupt = try ReviewCLIProbe.run(["status", "--json"], rawSnapshot: "{broken")
        for output in [missing, corrupt] {
            XCTAssertEqual(output.status, 69)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(
                with: Data(output.text.utf8)) as? [String: Any])
            XCTAssertTrue((object["paid_capacity_used"] as? [String: Any])?["used_percent"] is NSNull)
        }
        XCTAssertTrue(missing.stderr.contains("no usage snapshot found"))
        XCTAssertTrue(corrupt.stderr.contains("is not valid JSON"))
        XCTAssertNotEqual(missing.stderr, corrupt.stderr)
    }

    func testLegacySnapshotHasNullCapacityAndUnavailableExit() throws {
        let snapshot = AgentSnapshot(generatedAt: Date(), providers: [],
                                     aggregateUtilizationPercent: nil, recommendation: nil)
        let output = try ReviewCLIProbe.run(["status", "--json"], snapshot: snapshot)
        XCTAssertEqual(output.status, 69)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.text.utf8)) as? [String: Any])
        XCTAssertTrue((object["paid_capacity_used"] as? [String: Any])?["used_percent"] is NSNull)
        let text = try ReviewCLIProbe.run(["status"], snapshot: snapshot).text
        XCTAssertTrue(text.contains("Paid plans used this week: unknown"))
    }
}
