import XCTest
@testable import AIUsageDashboardCore

final class StoppedAppAdviceTests: XCTestCase {
    func testStaleAdviceIncludesLastReadingAge() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = AgentSnapshot(generatedAt: now.addingTimeInterval(-7 * 86_400),
                                     providers: [], aggregateUtilizationPercent: nil, recommendation: nil)
        let output = RouteFormatting.output(snapshot, now: now, appIsRunning: { false })
        XCTAssertEqual(output.status, "unavailable")
        XCTAssertEqual(output.exitCode, 69)
        XCTAssertTrue(output.advice.contains("Last reading: 7 days ago."), output.advice)
    }

    func testInjectedProcessStatesShareAdviceAcrossRouteAndMCP() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = AgentSnapshot(generatedAt: now.addingTimeInterval(-7 * 86_400),
                                     providers: [], aggregateUtilizationPercent: nil, recommendation: nil)
        let directory = try CLITestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try CLITestSupport.writeSnapshot(snapshot, in: directory)
        let cases: [(Bool?, String)] = [
            (false, "Tokei isn't running. Last reading: 7 days ago. Open it with: open -a Tokei"),
            (true, "Plan readings are out of date. Refresh Tokei before routing work. Last reading: 7 days ago."),
            (nil, "Plan readings are out of date. Refresh Tokei before routing work.")
        ]
        for (running, expected) in cases {
            let reader = SnapshotReader(fileURL: url, now: { now }, appIsRunning: { running })
            let read = try reader.read()
            let route = RouteFormatting.output(read, now: now, appIsRunning: reader.appIsRunning)
            XCTAssertEqual(route.advice, expected)
            XCTAssertEqual(route.status, "unavailable")
            XCTAssertEqual(route.exitCode, 69)
            XCTAssertTrue(route.stale)
            XCTAssertTrue(route.rows.isEmpty)
            let capture = FrameCapture()
            let server = MCPServer(reader: reader, version: mcpTestVersion, output: capture.write)
            server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_route"}}"#)
            let result = try XCTUnwrap(try capture.onlyObject()["result"] as? [String: Any])
            let content = try toolCallText(result)
            XCTAssertFalse(content.isError)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(content.text.utf8)) as? [String: Any])
            XCTAssertEqual(payload["advice"] as? String, expected)
            XCTAssertEqual(Set(payload.keys),
                           ["generatedAt", "stale", "status", "rows", "unknown", "advice", "going_to_waste"])
            server.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_usage"}}"#)
            let usage = try XCTUnwrap(try capture.object(at: 1)["result"] as? [String: Any])
            let blocks = try XCTUnwrap(usage["content"] as? [[String: Any]])
            XCTAssertEqual(blocks.last?["text"] as? String, expected)
        }
    }

    func testClosedButFreshStillRoutesWithoutCheckingProcess() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let row = AgentRouteRow(id: "codex:1", provider: "codex", providerName: "Codex", accountLabel: nil,
                                windowType: "weekly", windowLabel: nil, remainingPercent: 70, resetAt: nil,
                                secondsToReset: nil, paceState: nil, disposition: "ready", reason: "",
                                validUntil: now.addingTimeInterval(300), expiringAt: nil)
        let snapshot = AgentSnapshot(generatedAt: now, providers: [], aggregateUtilizationPercent: nil,
                                     recommendation: nil, route: AgentRoute(generatedAt: now, rows: [row], unknown: []))
        var probes = 0
        let route = RouteFormatting.output(snapshot, now: now, appIsRunning: { probes += 1; return false })
        XCTAssertEqual(probes, 0)
        XCTAssertEqual(route.exitCode, 0)
        XCTAssertEqual(route.status, "ready")
        XCTAssertEqual(route.rows.count, 1)
        XCTAssertEqual(route.advice, "Send the next task to Codex. This plan has 70% left in its tightest window.")
    }

    func testMissingSnapshotWithInjectedProcessStatesKeepsMCPErrorContract() throws {
        let states: [Bool?] = [false, true, nil]
        for running in states {
            let reader = SnapshotReader(fileURL: CLITestSupport.missingSnapshotURL(), appIsRunning: { running })
            let expected = running == false
                ? "Tokei isn't running. No usage snapshot is available. Open it with: open -a Tokei"
                : "No usage snapshot is available. Launch Tokei and retry."
            XCTAssertEqual(reader.missingSnapshotAdvice(), expected)
            let capture = FrameCapture()
            let server = MCPServer(reader: reader, version: mcpTestVersion, output: capture.write)
            server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_route"}}"#)
            let result = try XCTUnwrap(try capture.onlyObject()["result"] as? [String: Any])
            let content = try toolCallText(result)
            XCTAssertTrue(content.isError)
            XCTAssertEqual(content.text, expected)
            XCTAssertFalse(content.text.contains(reader.fileURL.path))
        }
    }

    func testRealHelperRouteStartAndStatusShareStaleAdviceAndKeepJSONContracts() throws {
        let snapshot = AgentSnapshot(generatedAt: Date().addingTimeInterval(-7 * 86_400),
                                     providers: [], aggregateUtilizationPercent: nil, recommendation: nil)
        let route = try ReviewCLIProbe.run(["route", "--json"], snapshot: snapshot)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(route.text.utf8)) as? [String: Any])
        let advice = try XCTUnwrap(payload["advice"] as? String)
        XCTAssertTrue(advice.contains("Last reading: 7 days ago."))
        XCTAssertEqual(route.status, 69)
        let start = try ReviewCLIProbe.run(["start", "--print"], snapshot: snapshot)
        XCTAssertEqual(start.status, 69)
        XCTAssertTrue(start.text.contains(advice), start.text)
        let status = try ReviewCLIProbe.run(["status"], snapshot: snapshot)
        XCTAssertEqual(status.status, 69)
        XCTAssertTrue(status.text.contains(advice), status.text)
        let json = try ReviewCLIProbe.run(["status", "--json"], snapshot: snapshot)
        let decoded = try AgentSnapshot.makeDecoder().decode(AgentSnapshot.self, from: Data(json.text.utf8))
        XCTAssertEqual(decoded.generatedAt.timeIntervalSince1970,
                       snapshot.generatedAt.timeIntervalSince1970, accuracy: 1)
        XCTAssertTrue(json.stderr.contains(advice), json.stderr)
        XCTAssertEqual(json.status, 69)
    }
}
