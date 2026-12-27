import Foundation
import XCTest
@testable import AIUsageDashboardCore

final class StartCommandTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try CLITestSupport.temporaryDirectory().appendingPathComponent("project with 'quotes' and spaces")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory.deletingLastPathComponent())
    }

    private func agent(_ name: String, exitCode: Int = 0) throws {
        let script = """
        #!/bin/sh
        printf 'FAKE \(name) pid=%s\\n' "$$"
        /bin/pwd -P
        printf '<%s>\\n' "$@"
        printf 'CODEX_HOME=<%s> CLAUDE_CONFIG_DIR=<%s>\\n' "$CODEX_HOME" "$CLAUDE_CONFIG_DIR"
        exit \(exitCode)
        """
        let url = directory.appendingPathComponent(name)
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func row(_ provider: String, id: String? = nil, remaining: Double = 62) -> AgentRouteRow {
        AgentRouteRow(id: id ?? provider, provider: provider, providerName: "untrusted", accountLabel: nil,
                      windowType: "weekly", windowLabel: nil, remainingPercent: remaining,
                      resetAt: Date().addingTimeInterval(172_810), secondsToReset: nil, paceState: nil,
                      disposition: remaining > 15 ? "ready" : "avoid", reason: "untrusted",
                      validUntil: Date().addingTimeInterval(300), expiringAt: nil)
    }

    private func snapshot(_ rows: [AgentRouteRow], age: TimeInterval = 0,
                          accounts: [AgentAccount] = []) -> AgentSnapshot {
        let now = Date().addingTimeInterval(-age)
        let providers = accounts.isEmpty ? [] : [AgentProvider(id: "codex", displayName: "Codex", windows: [],
            tokensToday: nil, lastUpdated: now, accounts: accounts)]
        return AgentSnapshot(generatedAt: now, providers: providers, aggregateUtilizationPercent: nil,
                             recommendation: nil, route: AgentRoute(generatedAt: now, rows: rows, unknown: []))
    }

    private func run(_ args: [String] = [], snapshot: AgentSnapshot? = nil) throws -> ReviewCLIProbe.Output {
        try ReviewCLIProbe.run(["start"] + args, snapshot: snapshot,
                               environment: ["PATH": directory.path, "CODEX_HOME": "inherited codex",
                                             "CLAUDE_CONFIG_DIR": "inherited claude"], currentDirectory: directory)
    }

    func testExecPreservesFolderLiteralArgumentsAndExitCode() throws {
        try agent("codex", exitCode: 37)
        try agent("claude")
        let args = ["space here", "a'quote\"", "$(touch unwanted)", "", "--print", "--for", "gemini"]
        let result = try run(["--"] + args, snapshot: snapshot([row("codex"), row("claude_code")]))
        XCTAssertEqual(result.status, 37, result.text + result.stderr)
        XCTAssertEqual(result.reason, .exit)
        XCTAssertTrue(result.text.contains("FAKE codex pid=\(result.pid)\n"), result.text)
        XCTAssertTrue(result.text.hasPrefix("Starting Codex: 62% unused, resets in 2 d\n"), result.text)
        XCTAssertTrue(result.text.contains(directory.resolvingSymlinksInPath().path + "\n"), result.text)
        XCTAssertTrue(result.text.contains(args.map { "<\($0)>\n" }.joined()), result.text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("unwanted").path))
    }

    func testSkipsUnsupportedAndMissingCommandsInRouteOrder() throws {
        try agent("claude")
        let result = try run(snapshot: snapshot([row("copilot"), row("codex"), row("claude_code")]))
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.text.contains("Skipping Copilot: no launch command."), result.text)
        XCTAssertTrue(result.text.contains("Skipping Codex: codex is not on PATH."), result.text)
        XCTAssertTrue(result.text.contains("Starting Claude Code:"), result.text)
        XCTAssertTrue(result.text.contains("FAKE claude"), result.text)
        let missing = try run(snapshot: snapshot([row("codex")]))
        XCTAssertEqual(missing.status, 69)
        XCTAssertFalse(missing.text.contains("FAKE"))
    }

    func testPrintAndProviderFilterNeverLaunchAnAgent() throws {
        try agent("codex")
        try agent("claude")
        let value = snapshot([row("codex"), row("claude_code")])
        let result = try run(["--print", "--for", "claude_code"], snapshot: value)
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.text.contains("Starting Claude Code:"), result.text)
        XCTAssertFalse(result.text.contains("FAKE"))
        let filtered = try run(["--for", "gemini"], snapshot: value)
        XCTAssertEqual(filtered.status, 69)
        XCTAssertFalse(filtered.text.contains("FAKE"))
    }

    func testUnavailableExhaustedAndInvalidArgumentsStartNothing() throws {
        try agent("codex")
        for (value, args, code) in [
            (snapshot([row("codex")], age: 601), [String](), Int32(69)),
            (snapshot([row("codex", remaining: 15)]), [], 1),
            (snapshot([]), [], 69),
            (snapshot([row("codex")]), ["--for"], 64),
            (snapshot([row("codex")]), ["--for", "invalid"], 64),
            (snapshot([row("codex")]), ["--print", "--print"], 64),
            (snapshot([row("codex")]), ["--json"], 64)
        ] {
            let result = try run(args, snapshot: value)
            XCTAssertEqual(result.status, code, result.text)
            XCTAssertFalse(result.text.contains("FAKE"), result.text)
        }
        XCTAssertEqual(try run().status, 69)
        XCTAssertTrue(try ReviewCLIProbe.run(["help"]).text.contains("tokei start"))
    }

    func testRankedAccountPositionSetsOnlyItsValidatedSelector() throws {
        try agent("codex")
        func account(_ selector: AccountSelector) -> AgentAccount {
            AgentAccount(id: "not a selector", label: "same label", windows: [], tokensToday: nil, selector: selector)
        }
        let valid = account(AccountSelector(env: ["CODEX_HOME": directory.path]))
        let other = account(AccountSelector(env: ["CODEX_HOME": directory.deletingLastPathComponent().path]))
        let value = snapshot([row("codex", id: "codex:2"), row("codex", id: "codex:1")], accounts: [other, valid])
        let result = try run(snapshot: value)
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.text.contains("CODEX_HOME=<\(directory.path)> CLAUDE_CONFIG_DIR=<inherited claude>"), result.text)
        for env in [["CLAUDE_CONFIG_DIR": directory.path], ["CODEX_HOME": "relative"],
                    ["CODEX_HOME": directory.path, "CLAUDE_CONFIG_DIR": directory.path],
                    ["CODEX_HOME": directory.appendingPathComponent("missing").path]] {
            let invalid = snapshot([row("codex", id: "codex:1")], accounts: [account(AccountSelector(env: env))])
            let result = try run(snapshot: invalid)
            XCTAssertEqual(result.status, 0)
            XCTAssertTrue(result.text.contains("CODEX_HOME=<inherited codex> CLAUDE_CONFIG_DIR=<inherited claude>"), result.text)
        }
    }
}
