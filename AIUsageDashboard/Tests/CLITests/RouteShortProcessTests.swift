import XCTest
@testable import AIUsageDashboardCore

final class RouteShortProcessTests: XCTestCase {
    private func snapshot(label: String? = nil, age: TimeInterval = 0,
                          remaining: Double = 62, provider: String = "codex",
                          reset: TimeInterval? = 172_900) -> AgentSnapshot {
        let now = Date()
        let generated = now.addingTimeInterval(-age)
        let row = AgentRouteRow(
            id: "fixture", provider: provider, providerName: "Untrusted saved name", accountLabel: label,
            windowType: "weekly", windowLabel: nil, remainingPercent: remaining,
            resetAt: reset.map { now.addingTimeInterval($0) }, secondsToReset: reset,
            paceState: "behind", disposition: remaining <= 15 ? "avoid" : "ready", reason: "saved prose",
            validUntil: now.addingTimeInterval(300), expiringAt: nil)
        return AgentSnapshot(generatedAt: generated, providers: [], aggregateUtilizationPercent: nil,
                             recommendation: nil, route: AgentRoute(generatedAt: generated, rows: [row], unknown: []))
    }

    func testReadyAndProviderFilterThroughHelper() throws {
        let value = snapshot()
        for arguments in [["route", "--short"], ["route", "--short", "--for", "codex"]] {
            let result = try ReviewCLIProbe.run(arguments, snapshot: value)
            XCTAssertEqual(result.status, 0)
            XCTAssertEqual(result.text, "Codex 62% unused, 2d\n")
            XCTAssertEqual(result.stderr, "")
        }
        let claude = try ReviewCLIProbe.run(["route", "--short"], snapshot: snapshot(provider: "claude_code"))
        XCTAssertEqual(claude.text, "Claude Code 62% unused, 2d\n")
        let filtered = try ReviewCLIProbe.run(["route", "--short", "--for", "gemini"], snapshot: value)
        XCTAssertEqual(filtered.status, 69)
        XCTAssertEqual(filtered.text, "")
        XCTAssertEqual(filtered.stderr, "")
    }

    func testUnavailableAndExhaustedAreSilentWithExistingExits() throws {
        for value in [snapshot(age: 601), snapshot(remaining: 0), nil] {
            let normal = try ReviewCLIProbe.run(["route"], snapshot: value)
            let result = try ReviewCLIProbe.run(["route", "--short"], snapshot: value)
            XCTAssertEqual(result.status, normal.status)
            XCTAssertEqual(result.text, "")
            XCTAssertEqual(result.stderr, "")
        }
    }

    func testLabelsAreBoundedPlainAndNeverEmailAddresses() throws {
        for (label, expected) in [
            ("Work", "Codex (Work) 62% unused, 2d\n"),
            (String(repeating: "x", count: 48), nil),
            ("Wo\nr\tk\u{1b}", "Codex (Work) 62% unused, 2d\n"),
            ("person@example.com", "Codex (account) 62% unused, 2d\n")
        ] as [(String, String?)] {
            let result = try ReviewCLIProbe.run(["route", "--short"], snapshot: snapshot(label: label))
            XCTAssertEqual(result.status, 0)
            XCTAssertEqual(result.stderr, "")
            XCTAssertLessThanOrEqual(result.text.dropLast().count, 40)
            XCTAssertTrue(result.text.hasPrefix("Codex ("))
            XCTAssertTrue(result.text.hasSuffix(") 62% unused, 2d\n"))
            XCTAssertFalse(result.text.contains("@"))
            let controls = result.text.dropLast().unicodeScalars.filter { CharacterSet.controlCharacters.contains($0) }
            XCTAssertTrue(controls.isEmpty)
            if let expected { XCTAssertEqual(result.text, expected) }
        }
    }

    func testJSONConflictAndDuplicateAreArgumentErrors() throws {
        for flags in [["--short", "--json"], ["--json", "--short"], ["--short", "--short"]] {
            XCTAssertEqual(try ReviewCLIProbe.run(["route"] + flags, snapshot: snapshot()).status, 64)
        }
    }

    func testDemoFixtureExportsSnapshotForTerminalProof() throws {
        let now = Date()
        let value = AgentSnapshotWriter.buildSnapshot(from: DemoFixture.snapshots(now: now),
                                                      generatedAt: now, quotaSamples: [])
        let result = try ReviewCLIProbe.run(["route", "--short"], snapshot: value)
        XCTAssertEqual(result.status, 0)
        XCTAssertFalse(result.text.isEmpty)
        XCTAssertLessThanOrEqual(result.text.dropLast().count, 40)
        XCTAssertEqual(result.stderr, "")
        let attachment = XCTAttachment(data: try AgentSnapshot.makeEncoder().encode(value),
                                       uniformTypeIdentifier: "public.json")
        attachment.name = "route-short-demo.json"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testOrdinaryTextBytesAreUnchangedAndUnknownResetIsOmitted() throws {
        let value = snapshot(reset: nil)
        let result = try ReviewCLIProbe.run(["route"], snapshot: value)
        XCTAssertEqual(result.text, "Send the next task to Codex. This plan has room to spare relative to its pace.\n"
                       + "Codex: 62% left · weekly window · reset unknown · under pace\n")
        XCTAssertEqual(result.stderr, "")
        XCTAssertEqual(try ReviewCLIProbe.run(["route", "--short"], snapshot: value).text, "Codex 62% unused\n")
    }
}
