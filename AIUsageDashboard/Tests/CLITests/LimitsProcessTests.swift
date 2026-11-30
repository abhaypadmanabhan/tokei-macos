import XCTest
@testable import AIUsageDashboardCore

final class LimitsProcessTests: XCTestCase {
    func testSnapshotAndExportKeepQuotaAndDropCredentialMetadata() async throws {
        let credential = "sk-" + String(repeating: "fixture", count: 7)
        let now = Date()
        let window = QuotaWindow(providerID: .codex, type: .session, used: 30, limit: 100,
                                 resetAt: now.addingTimeInterval(3_600), confidence: .providerReported,
                                 source: "Bearer " + credential, label: credential,
                                 bucketKey: credential, observedAt: now)
        let provider = ProviderSnapshot(providerID: .codex, displayName: "Codex",
                                        authStatus: .authenticated, quotaWindows: [window],
                                        todayUsage: .unavailable, weekUsage: .unavailable)
        let directory = try CLITestSupport.temporaryDirectory()
        let writer = AgentSnapshotWriter(directory: directory)
        let url = await writer.location
        trackForCleanup(url)
        let written = await writer.write(from: [provider], generatedAt: now)
        XCTAssertTrue(written)
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains(credential))

        let result = try run(["--json"], at: url)
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.diagnostic, "")
        XCTAssertFalse(try XCTUnwrap(String(bytes: result.output, encoding: .utf8)).contains(credential))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: result.output) as? [String: Any])
        XCTAssertEqual(root["version"] as? Int, 1)
        let accounts = try XCTUnwrap(root["accounts"] as? [[String: Any]])
        let codex = try XCTUnwrap(accounts.first { $0["provider"] as? String == "codex" })
        XCTAssertEqual(codex["id"] as? String, "codex:default")
        let windows = try XCTUnwrap(codex["windows"] as? [[String: Any]])
        XCTAssertEqual(windows.first?["usedPercent"] as? Double, 30)
        XCTAssertEqual(windows.first?["remainingPercent"] as? Double, 70)
        XCTAssertEqual(windows.first?["kind"] as? String, "session")
        XCTAssertEqual(accounts.first { $0["provider"] as? String == "cursor" }?["status"] as? String, "unavailable")
    }

    func testMissingStaleAndBadArguments() throws {
        let directory = try CLITestSupport.temporaryDirectory()
        let missing = directory.appendingPathComponent("missing.json")
        trackForCleanup(missing)
        XCTAssertEqual(try run(["--json"], at: missing).code, 69)
        XCTAssertEqual(try run(["--json", "--json"], at: missing).code, 64)
        let stale = AgentSnapshot(generatedAt: Date().addingTimeInterval(-601), providers: [],
                                  aggregateUtilizationPercent: nil, recommendation: nil)
        let url = try CLITestSupport.writeSnapshot(stale, in: directory)
        XCTAssertEqual(try run(["--json"], at: url).code, 69)
    }

    func testCachedAndExpiredAccountWindowsKeepTheirPercentages() throws {
        let now = Date()
        let recent = AgentWindow(type: "weekly", usedPercent: 100.0 / 3,
                                 resetsAt: now.addingTimeInterval(60), confidence: "official",
                                 source: "fixture", observedAt: now.addingTimeInterval(-700))
        let old = AgentWindow(type: "weekly", usedPercent: 75,
                              resetsAt: now.addingTimeInterval(-10), confidence: "official",
                              source: "fixture", observedAt: now.addingTimeInterval(-1_900))
        let id = "codex:" + String(repeating: "a", count: 64)
        let accounts = [
            AgentAccount(id: "/fixture/one", label: "one", windows: [recent], tokensToday: nil, accountID: id),
            AgentAccount(id: "/fixture/two", label: "two", windows: [old], tokensToday: nil)
        ]
        let provider = AgentProvider(id: "codex", displayName: "Codex", windows: [recent],
                                     tokensToday: nil, lastUpdated: now, accounts: accounts)
        let snapshot = AgentSnapshot(generatedAt: now, providers: [provider],
                                     aggregateUtilizationPercent: nil, recommendation: nil)
        let directory = try CLITestSupport.temporaryDirectory()
        let url = try CLITestSupport.writeSnapshot(snapshot, in: directory)
        trackForCleanup(url)
        let result = try run(["--json"], at: url)
        XCTAssertEqual(result.code, 0)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: result.output) as? [String: Any])
        let rows = try XCTUnwrap(root["accounts"] as? [[String: Any]])
        let exported = rows.filter { $0["provider"] as? String == "codex" }
        XCTAssertEqual(exported.count, 2)
        XCTAssertEqual(exported.first?["id"] as? String, id)
        XCTAssertEqual(exported.last?["reasonCode"] as? String, "stale")
        let windows = try exported.map { row in
            let accountWindows = try XCTUnwrap(row["windows"] as? [[String: Any]])
            return try XCTUnwrap(accountWindows.first)
        }
        XCTAssertEqual(windows.first?["usedPercent"] as? Double, 100.0 / 3)
        XCTAssertEqual(windows.first?["stale"] as? Bool, false)
        XCTAssertEqual(windows.last?["usedPercent"] as? Double, 75)
        XCTAssertEqual(windows.last?["stale"] as? Bool, true)
    }

    func testUnavailableAndInvalidSnapshots() throws {
        let directory = try CLITestSupport.temporaryDirectory()
        let now = Date()
        let current = AgentSnapshot(generatedAt: now, providers: [], aggregateUtilizationPercent: nil,
                                    recommendation: nil)
        let url = try CLITestSupport.writeSnapshot(current, in: directory)
        trackForCleanup(url)
        let result = try run(["--json"], at: url)
        XCTAssertEqual(result.code, 69)
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: result.output))

        let future = AgentSnapshot(generatedAt: now.addingTimeInterval(300), providers: [],
                                   aggregateUtilizationPercent: nil, recommendation: nil)
        _ = try CLITestSupport.writeSnapshot(future, in: directory)
        XCTAssertEqual(try run(["--json"], at: url).code, 69)
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: AgentSnapshot.makeEncoder().encode(current))
            as? [String: Any])
        raw["schemaVersion"] = 999
        try JSONSerialization.data(withJSONObject: raw).write(to: url)
        XCTAssertEqual(try run(["--json"], at: url).code, 69)
        try Data("{".utf8).write(to: url)
        XCTAssertEqual(try run(["--json"], at: url).code, 69)
    }

    private struct Result {
        let code: Int32
        let output: Data
        let diagnostic: String
    }

    private func run(_ args: [String], at snapshot: URL) throws -> Result {
        let process = Process()
        process.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("tokei")
        process.arguments = ["limits"] + args
        process.environment = ["TOKEI_SNAPSHOT_PATH": snapshot.path]
        let output = Pipe()
        let diagnostic = Pipe()
        process.standardOutput = output
        process.standardError = diagnostic
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let error = diagnostic.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(code: process.terminationStatus, output: data,
                      diagnostic: try XCTUnwrap(String(bytes: error, encoding: .utf8)))
    }
}
