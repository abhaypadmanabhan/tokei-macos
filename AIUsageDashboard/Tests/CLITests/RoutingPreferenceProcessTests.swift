import XCTest
@testable import AIUsageDashboardCore

/// Uses the pre-existing writer API so the same test runs against dev unchanged.
final class RoutingPreferenceProcessTests: XCTestCase {
    func testStoredOptOutReachesCLIAndMCPWithoutHidingQuota() async throws {
        try await checkStoredExclusions(temporary: false)
    }

    func testStoredSkipReachesCLIStartAndMCPWithoutHidingQuota() async throws {
        try await checkStoredExclusions(temporary: true)
    }

    private func checkStoredExclusions(temporary: Bool) async throws {
        let defaults = UserDefaults.standard
        let key = temporary ? RoutingPreferences.skippedProvidersKey : RoutingPreferences.excludedProvidersKey
        let previous = defaults.object(forKey: key)
        defer {
            if let previous {
                defaults.set(previous, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let providers = providers(now: now)
        let directory = try CLITestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for command in ["codex", "claude"] {
            let executable = directory.appendingPathComponent(command)
            try Data("#!/bin/sh\nexit 99\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }
        let writer = AgentSnapshotWriter(directory: directory)
        for excluded in [["codex"], ["codex", "claude_code"], [String]()] {
            if temporary {
                defaults.set(Dictionary(uniqueKeysWithValues: excluded.map {
                    ($0, now.addingTimeInterval(600).timeIntervalSince1970)
                }), forKey: key)
            } else {
                defaults.set(excluded, forKey: key)
            }
            XCTAssertEqual(RoutingPreferences.excludedProviders(now: now).map(\.rawValue).sorted(), excluded.sorted(),
                           "saved=\(String(describing: defaults.object(forKey: key)))")
            let written = await writer.write(from: providers, generatedAt: now, quotaSamples: [])
            XCTAssertTrue(written)
            let url = await writer.location
            let snapshot = try AgentSnapshot.makeDecoder().decode(AgentSnapshot.self, from: Data(contentsOf: url))
            XCTAssertEqual(snapshot.providers.map(\.id), ["codex", "claude_code"])
            XCTAssertTrue(snapshot.providers.allSatisfy { !$0.windows.isEmpty })
            let expected = Set(["codex", "claude_code"]).subtracting(excluded)
            XCTAssertEqual(Set(snapshot.route?.rows.map(\.provider) ?? []), expected)
            XCTAssertEqual(Set(snapshot.burn?.expiring.map(\.provider) ?? []), expected)
            XCTAssertFalse(excluded.contains(snapshot.recommendation?.routeTo ?? ""))
            let cli = try ReviewCLIProbe.run(["route", "--json"], snapshot: snapshot)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(cli.text.utf8)) as? [String: Any])
            try assertPayload(payload, providers: expected)
            if expected.isEmpty {
                XCTAssertFalse((payload["advice"] as? String ?? "").isEmpty)
            }
            try checkStartAndMCP(snapshot: snapshot, url: url, directory: directory, expected: expected)
        }
    }

    private func providers(now: Date) -> [ProviderSnapshot] {
        [ProviderID.codex, .claudeCode].map { id in
            ProviderSnapshot(providerID: id, displayName: id == .codex ? "Codex" : "Claude Code",
                             authStatus: .authenticated,
                             quotaWindows: [QuotaWindow(providerID: id, type: .fiveHour, used: 20, limit: 100,
                                resetAt: now.addingTimeInterval(600), confidence: .providerReported,
                                source: "fixture", observedAt: now)],
                             todayUsage: .unavailable, weekUsage: .unavailable)
        }
    }

    private func checkStartAndMCP(snapshot: AgentSnapshot, url: URL, directory: URL,
                                  expected: Set<String>) throws {
        for provider in ["codex", "claude_code"] {
            let start = try ReviewCLIProbe.run(["start", "--print", "--for", provider], snapshot: snapshot,
                                               environment: ["PATH": directory.path])
            XCTAssertEqual(start.status == 0, expected.contains(provider), start.text + start.stderr)
        }
        let helper = try MCPProcessHarness(snapshotURL: url)
        defer { helper.stop() }
        try helper.write(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_route"}}"# + "\n")
        let response = try helper.response(id: 1, timeout: 2)
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let content = try toolCallText(result)
        let mcp = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(content.text.utf8)) as? [String: Any])
        try assertPayload(mcp, providers: expected)
    }

    private func assertPayload(_ payload: [String: Any], providers: Set<String>) throws {
        let rows = try XCTUnwrap(payload["rows"] as? [[String: Any]])
        XCTAssertEqual(Set(rows.compactMap { $0["provider"] as? String }), providers)
        let waste = try XCTUnwrap(payload["going_to_waste"] as? [[String: Any]])
        XCTAssertEqual(Set(waste.compactMap { $0["provider"] as? String }), providers)
    }
}
