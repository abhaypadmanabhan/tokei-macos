import XCTest
@testable import AIUsageDashboardCore

final class ClaudeStatusLineTests: XCTestCase {
    private var home: URL!
    private var statusLine: ClaudeStatusLine!
    private var settingsURL: URL { statusLine.configDirectory.appendingPathComponent("settings.json") }
    private var helper: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("tokei")
    }

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("Claude's home \(UUID().uuidString)", isDirectory: true)
        statusLine = ClaudeStatusLine(home: home)
        try FileManager.default.createDirectory(at: statusLine.configDirectory, withIntermediateDirectories: true)
        try writeIdentity("fixture-first-account")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    // The merged dev status tests used the retired OAuth client. These exercise the
    // replacement provider path; generic cooldown/failure/cache-age tests stay in place.
    func testProviderWithoutSetupReportsNoQuotaSource() async throws {
        let snapshot = try await ClaudeCodeProvider(accounts: [], discoveryHome: home, environment: [:]).fetchSnapshot()
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .noQuotaSource)
        XCTAssertEqual(snapshot.authStatus, .unknown)
        XCTAssertTrue(snapshot.quotaWindows.allSatisfy { $0.used == nil })
    }

    func testProviderWaitingForStatusLineDoesNotInventQuota() async throws {
        try statusLine.enable(helper: helper)
        let snapshot = try await ClaudeCodeProvider(accounts: [], discoveryHome: home, environment: [:]).fetchSnapshot()
        XCTAssertEqual(statusLine.status(), .waiting)
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .noQuotaSource)
        XCTAssertTrue(snapshot.quotaWindows.allSatisfy { $0.used == nil })
    }

    func testProviderRejectsAReadingFromTheFuture() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try statusLine.enable(helper: helper)
        try capture(payload(now: now.addingTimeInterval(60)), now: now.addingTimeInterval(60))
        let provider = ClaudeCodeProvider(accounts: [], discoveryHome: home, environment: [:], now: { now })
        let snapshot = try await provider.fetchSnapshot()
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .noQuotaSource)
        XCTAssertTrue(snapshot.quotaWindows.allSatisfy { $0.used == nil })
    }

    func testProviderRefreshKeepsTheReadingsOwnTimestamp() async throws {
        let observed = Date(timeIntervalSince1970: 1_800_000_000)
        try statusLine.enable(helper: helper)
        try capture(payload(now: observed), now: observed)
        let provider = ClaudeCodeProvider(accounts: [], discoveryHome: home, environment: [:],
                                          now: { observed.addingTimeInterval(420) })
        let snapshot = try await provider.fetchSnapshot()
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .eligible)
        XCTAssertEqual(snapshot.quotaWindows.map(\.observedAt), [observed, observed])
        XCTAssertEqual(SavedAgeCopy.dataAt(lastSyncedAt: snapshot.lastSyncedAt, snapshots: [snapshot]), observed)
    }

    func testProviderRefreshReadsNewStatusLineWithoutNetworkRetryDelay() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try statusLine.enable(helper: helper)
        try capture(payload(now: now), now: now)
        let provider = ClaudeCodeProvider(accounts: [], discoveryHome: home, environment: [:],
                                          now: { now.addingTimeInterval(1) })
        let before = try await provider.fetchSnapshot()
        XCTAssertEqual(before.quotaWindows.map(\.used), [0, 41.5])
        try capture(payload(now: now, weekly: 93), now: now.addingTimeInterval(1))
        let after = try await provider.fetchSnapshot()
        XCTAssertEqual(after.quotaWindows.map(\.used), [0, 93])
        XCTAssertEqual(after.accounts?.first?.quotaStatus, .eligible)
    }

    func testInstalledCommandKeepsOriginalOutputAndWritesOnlyPlanFields() async throws {
        let original = "printf '%s\\n' 'original status'; /bin/cat\n"
        try writeSettings(["statusLine": ["type": "command", "command": original, "padding": 7]])

        XCTAssertEqual(statusLine.status(), .off)
        try statusLine.enable(helper: helper)
        let settings = try readSettings()
        let entry = try XCTUnwrap(settings["statusLine"] as? [String: Any])
        let command = try XCTUnwrap(entry["command"] as? String)
        XCTAssertEqual(entry["padding"] as? Int, 7)
        XCTAssertEqual(statusLine.status(), .waiting)
        try statusLine.enable(helper: helper)
        XCTAssertEqual(try registration().command, command, "repeat consent must not wrap a wrapper")

        let data = payload(now: Date())
        XCTAssertEqual(try run(command, with: data), Data("original status\n".utf8) + data)
        let cached = try savedJSON()
        XCTAssertEqual(Set(cached.keys), ["rates", "observedAt"])
        let rates = try XCTUnwrap(cached["rates"] as? [String: [String: Double]])
        XCTAssertEqual(Set(rates.keys), ["five_hour", "seven_day"])
        XCTAssertEqual(Set(try XCTUnwrap(rates["five_hour"]).keys), ["used_percentage", "resets_at"])
        XCTAssertEqual(rates["five_hour"]?["used_percentage"], 0)
        XCTAssertEqual(rates["seven_day"]?["used_percentage"], 41.5)
        XCTAssertFalse(String(describing: cached).contains("private-fixture-marker"))

        let provider = ClaudeCodeProvider(accounts: [], discoveryHome: home, environment: [:])
        let snapshot = try await provider.fetchSnapshot()
        let agent = AgentSnapshotWriter.buildSnapshot(from: [snapshot], generatedAt: Date(), quotaSamples: [])
        let exported = try XCTUnwrap(String(data: JSONEncoder().encode(agent), encoding: .utf8))
        XCTAssertEqual(snapshot.quotaWindows.map(\.used), [0, 41.5])
        XCTAssertFalse(exported.contains("private-fixture-marker"))

        var edited = settings
        edited["showTips"] = false
        try writeSettings(edited)
        try statusLine.disable()
        let restored = try readSettings()
        XCTAssertEqual((restored["statusLine"] as? [String: Any])?["command"] as? String, original)
        XCTAssertEqual((restored["statusLine"] as? [String: Any])?["padding"] as? Int, 7)
        XCTAssertEqual(restored["showTips"] as? Bool, false)
        XCTAssertEqual(statusLine.status(), .off)
        XCTAssertEqual(try run(command, with: data), Data("original status\n".utf8) + data)
        XCTAssertTrue(try readingFiles().isEmpty, "open sessions cannot recreate a disabled reading")
    }

    func testProviderAttributesPlanOnlyToOptedInAccountAndAgesEachWindow() async throws {
        let alt = home.appendingPathComponent(".claude-other/projects", isDirectory: true)
        try FileManager.default.createDirectory(at: alt, withIntermediateDirectories: true)
        let identityURL = alt.deletingLastPathComponent().appendingPathComponent(".claude.json")
        try Data(#"{"oauthAccount":{"accountUuid":"fixture-other-account"}}"#.utf8).write(to: identityURL)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try statusLine.enable(helper: helper)
        try capture(payload(now: now), now: now)

        let provider = ClaudeCodeProvider(accounts: [], discoveryHome: home, environment: [:], now: { now })
        let snapshot = try await provider.fetchSnapshot()
        let accounts = try XCTUnwrap(snapshot.accounts)
        let primary = try XCTUnwrap(accounts.first { $0.label == "default" })
        let other = try XCTUnwrap(accounts.first { $0.label == "other" })
        XCTAssertEqual(primary.quotaStatus, .eligible)
        XCTAssertEqual(snapshot.headlineAccountID, primary.id)
        XCTAssertEqual(snapshot.quotaWindows.map(\.used), [0, 41.5])
        XCTAssertEqual(snapshot.quotaWindows.map(\.observedAt), [now, now])
        XCTAssertEqual(other.quotaStatus, .noQuotaSource)
        XCTAssertTrue(other.quotaWindows.allSatisfy { $0.used == nil })

        let afterSession = ClaudeCodeProvider(accounts: [], discoveryHome: home, environment: [:],
                                             now: { now.addingTimeInterval(3_601) })
        let aged = try await afterSession.fetchSnapshot()
        let reported = aged.accounts?.first { $0.label == "default" }
        XCTAssertEqual(reported?.quotaWindows.map(\.type), [.weekly])

        try writeIdentity("fixture-switched-account")
        XCTAssertEqual(statusLine.status(), .reconnect)
        try capture(payload(now: now, weekly: 93), now: now)
        let switched = try await provider.fetchSnapshot()
        XCTAssertNil(switched.headlineAccountID)
        XCTAssertTrue(switched.quotaWindows.allSatisfy { $0.used == nil })
        try statusLine.enable(helper: helper)
        XCTAssertEqual(statusLine.status(), .waiting, "the next account starts without the prior reading")
    }

    func testEmptyMalformedAndOtherProfileUpdatesLeaveLastReadingAlone() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try statusLine.enable(helper: helper)
        let id = try registration().id
        try statusLine.capture(payload(now: now), registrationID: id, configOverride: nil, now: now)
        let next = now.addingTimeInterval(10)
        let ignored = [
            Data("{}".utf8), Data("not JSON".utf8),
            Data(#"{"rate_limits":{"five_hour":{"used_percentage":true,"resets_at":1800003600}}}"#.utf8),
            Data(#"{"rate_limits":{"seven_day":{"used_percentage":101,"resets_at":1800003600}}}"#.utf8)
        ]
        for data in ignored { try capture(data, now: next) }
        try capture(payload(now: now), now: next)
        try statusLine.capture(payload(now: next, weekly: 93), registrationID: id,
                               configOverride: home.appendingPathComponent(".claude-other").path, now: next)
        XCTAssertEqual(statusLine.status(), .received(now))
        XCTAssertEqual(try readingFiles().count, 1)
    }

    func testEnableAndDisableLeaveMalformedAndExternallyReplacedSettingsIntact() throws {
        let malformed = Data("not JSON".utf8)
        try malformed.write(to: settingsURL)
        XCTAssertThrowsError(try statusLine.enable(helper: helper))
        XCTAssertEqual(try Data(contentsOf: settingsURL), malformed)

        try writeSettings([:])
        try statusLine.enable(helper: helper)
        let replacement: [String: Any] = ["statusLine": ["type": "command", "command": "printf external"]]
        try writeSettings(replacement)
        try statusLine.disable()
        XCTAssertEqual((try readSettings()["statusLine"] as? [String: String])?["command"], "printf external")
        XCTAssertEqual(statusLine.status(), .off)
    }

    func testMovingTokeiKeepsTheExistingStatusLineWorking() throws {
        let installedHelper = home.appendingPathComponent("installed helper")
        try FileManager.default.createSymbolicLink(at: installedHelper, withDestinationURL: helper)
        try writeSettings(["statusLine": ["type": "command", "command": "printf old-output"]])
        try statusLine.enable(helper: installedHelper)
        let command = try registration().command

        try FileManager.default.removeItem(at: installedHelper)

        XCTAssertEqual(statusLine.status(), .reconnect)
        XCTAssertEqual(try run(command, with: payload(now: Date())), Data("old-output".utf8))
        try statusLine.enable(helper: helper)
        XCTAssertEqual(try registration().previousCommand, "printf old-output")
        XCTAssertEqual(statusLine.status(), .waiting)
    }

    func testReadingFileRefreshTargetsOnlyClaude() async throws {
        try statusLine.enable(helper: helper)
        let path = statusLine.readingsDirectory.appendingPathComponent("reading.json").path
        let watcher = FileWatcher(paths: FileWatcher.watchPaths(homeDirectory: home))
        let providers = await watcher.affectedProviders(for: .init(path: path))
        XCTAssertEqual(providers, [.claudeCode])
    }

    private func capture(_ data: Data, now: Date) throws {
        try statusLine.capture(data, registrationID: registration().id, configOverride: nil, now: now)
    }

    private func registration() throws -> ClaudeStatusRegistration {
        let settings = try ClaudeStatusSettings(data: Data(contentsOf: settingsURL))
        return try XCTUnwrap(settings.registration)
    }

    private func writeIdentity(_ name: String) throws {
        try Data(#"{"oauthAccount":{"accountUuid":"\#(name)"}}"#.utf8)
            .write(to: home.appendingPathComponent(".claude.json"), options: .atomic)
    }

    private func writeSettings(_ values: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: values).write(to: settingsURL, options: .atomic)
    }

    private func readSettings() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any])
    }

    private func readingFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: statusLine.readingsDirectory, includingPropertiesForKeys: nil)
    }

    private func savedJSON() throws -> [String: Any] {
        let url = try XCTUnwrap(readingFiles().first)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func payload(now: Date, weekly: Double = 41.5) -> Data {
        Data("""
        {"session_id":"private-fixture-marker","rate_limits":{
        "five_hour":{"used_percentage":0,"resets_at":\(now.timeIntervalSince1970 + 3_600)},
        "seven_day":{"used_percentage":\(weekly),"resets_at":\(now.timeIntervalSince1970 + 86_400)},
        "spend_limit":{"used_usd":25,"used_percentage":12}
        }}

        """.utf8)
    }

    private func run(_ command: String, with payload: Data) throws -> Data {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.currentDirectoryURL = home
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: payload)
        try input.fileHandleForWriting.close()
        let result = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return result
    }
}

extension ClaudeStatusLineTests {
    func testWasteNoteOptInAndSnapshotFailuresThroughInstalledCommand() throws {
        let original = "printf 'original\\n\\033[32munchanged\\033[0m'"
        try writeSettings(["statusLine": ["type": "command", "command": original]])
        try statusLine.enable(helper: helper)
        let command = try registration().command
        let expected = Data("original\n\u{1B}[32munchanged\u{1B}[0m".utf8)
        try writeWasteSnapshot()
        XCTAssertEqual(try run(command, with: payload(now: Date())), expected)
        try Data("true".utf8).write(to: statusLine.readingsDirectory.appendingPathComponent("show-waste"))
        let shown = try run(command, with: payload(now: Date()))
        XCTAssertTrue(shown.starts(with: expected))
        let note = try text(shown.dropFirst(expected.count))
        XCTAssertTrue(note.contains("Codex (work): 62% unused, resets in 2 d · tokei start"))
        XCTAssertLessThan(note.trimmingCharacters(in: .whitespacesAndNewlines).count, 60)
        for (provider, age) in [("codex", 601.0), ("codex", -120.0), ("claude_code", 0.0)] {
            try writeWasteSnapshot(provider: provider, age: age)
            XCTAssertEqual(try run(command, with: payload(now: Date())), expected)
        }
        let snapshot = home.appendingPathComponent("Library/Application Support/AIUsageDashboard/agent-snapshot.json")
        try writeWasteSnapshot(label: "person@example.com")
        let privateOutput = try text(run(command, with: payload(now: Date())))
        XCTAssertTrue(privateOutput.contains("Codex (account):"))
        XCTAssertFalse(privateOutput.contains("person@"))
        try writeWasteSnapshot(label: String(repeating: "a", count: 48))
        let longOutput = try run(command, with: payload(now: Date()))
        let longNote = try text(longOutput.dropFirst(expected.count))
        XCTAssertLessThan(longNote.trimmingCharacters(in: .whitespacesAndNewlines).count, 60)
        try writeWasteSnapshot(empty: true)
        XCTAssertEqual(try run(command, with: payload(now: Date())), expected)
        try Data("broken".utf8).write(to: snapshot)
        XCTAssertEqual(try run(command, with: payload(now: Date())), expected)
        try FileManager.default.removeItem(at: snapshot)
        XCTAssertEqual(try run(command, with: payload(now: Date())), expected)
    }

    func testWasteNoteFollowsFailingAndSlowPreviousCommands() throws {
        for original in ["printf previous; exit 7", "/bin/sleep 0.2; printf previous"] {
            try writeSettings(["statusLine": ["type": "command", "command": original]])
            try statusLine.enable(helper: helper)
            try Data("true".utf8).write(to: statusLine.readingsDirectory.appendingPathComponent("show-waste"))
            try writeWasteSnapshot()
            let output = try text(run(registration().command, with: payload(now: Date())))
            XCTAssertTrue(output.hasPrefix("previous\nCodex (work): 62% unused"))
            try statusLine.disable()
        }
    }

    private func text(_ data: Data) throws -> String {
        try XCTUnwrap(String(data: data, encoding: .utf8))
    }

    private func writeWasteSnapshot(provider: String = "codex", age: TimeInterval = 0,
                                    label: String = "work", empty: Bool = false) throws {
        let now = Date()
        let window = AgentWasteWindow(provider: provider, accountLabel: label,
                                      windowType: "weekly", windowLabel: nil,
                                      unusedPercent: 62, resetAt: now.addingTimeInterval(2 * 86_400 + 60),
                                      observedAt: now)
        let snapshot = AgentSnapshot(generatedAt: now.addingTimeInterval(-age), providers: [],
                                     aggregateUtilizationPercent: nil, recommendation: nil,
                                     route: AgentRoute(generatedAt: now.addingTimeInterval(-age), rows: [], unknown: [],
                                                       goingToWaste: empty ? [] : [window]))
        let url = home.appendingPathComponent("Library/Application Support/AIUsageDashboard/agent-snapshot.json")
        try AgentSnapshot.makeEncoder().encode(snapshot).write(to: url)
    }
}

extension ClaudeStatusLineTests {
    func testWasteSwitchUpgradesLegacyWrapperAndDisableRestoresOriginal() throws {
        let original = "printf legacy"
        try writeSettings(["statusLine": ["type": "command", "command": original]])
        try statusLine.enable(helper: helper)
        let registered = try registration()
        try writeSettings(["statusLine": ["type": "command", "command": registered.legacyCommand]])
        XCTAssertFalse(statusLine.showsWaste)
        try statusLine.setShowsWaste(true)
        XCTAssertTrue(statusLine.showsWaste)
        XCTAssertEqual(try registration().id, registered.id)
        XCTAssertEqual(try registration().command, registered.command)
        try writeWasteSnapshot()
        XCTAssertTrue(try text(run(registration().command, with: payload(now: Date())))
            .hasPrefix("legacy\nCodex"))
        try statusLine.setShowsWaste(false)
        XCTAssertEqual(try run(registration().command, with: payload(now: Date())), Data("legacy".utf8))
        try statusLine.setShowsWaste(true)
        try statusLine.disable()
        XCTAssertFalse(statusLine.showsWaste)
        XCTAssertEqual((try readSettings()["statusLine"] as? [String: String])?["command"], original)
        XCTAssertEqual(try run(registered.command, with: payload(now: Date())), Data("legacy".utf8))
    }

    func testPreviousOutputSurvivesHelperFailure() throws {
        let failedHelper = home.appendingPathComponent("failed-helper")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: failedHelper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: failedHelper.path)
        try writeSettings(["statusLine": ["type": "command", "command": "printf original; /bin/cat"]])
        try statusLine.enable(helper: failedHelper)
        try statusLine.setShowsWaste(true)
        let input = payload(now: Date())
        XCTAssertEqual(try run(registration().command, with: input), Data("original".utf8) + input)
    }
}
