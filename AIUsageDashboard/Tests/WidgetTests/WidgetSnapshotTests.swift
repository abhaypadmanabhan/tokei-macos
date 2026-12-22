import XCTest
@testable import AIUsageDashboardCore

final class WidgetSnapshotTests: XCTestCase {
    func testLiveProofWritesFreshUsage() throws {
        let (snapshot, now) = try publishedProof("live")
        XCTAssertEqual(snapshot.usage?.todayTokens, 12_400_000)
        XCTAssertEqual(snapshot.usage?.todayUSD, 3.68)
        XCTAssertEqual(snapshot.usage?.sevenDayTokens?.count, 7)
        XCTAssertNil(snapshot.issue)
        XCTAssertFalse(snapshot.showingSavedUsage)
        XCTAssertFalse(snapshot.isStale(at: now, lowPower: false))
    }

    func testStaleProofWritesUsagePastBothRealAgeThresholds() throws {
        let (snapshot, now) = try publishedProof("stale")
        XCTAssertNotNil(snapshot.usage)
        XCTAssertNil(snapshot.issue)
        XCTAssertFalse(snapshot.showingSavedUsage, "age alone must make the reading stale")
        XCTAssertTrue(snapshot.isStale(at: now, lowPower: false))
        XCTAssertTrue(snapshot.isStale(at: now, lowPower: true))
    }

    func testFailureProofKeepsCachedFiguresAndTheRetryIssue() throws {
        let (snapshot, now) = try publishedProof("failure")
        XCTAssertEqual(snapshot.usage?.todayTokens, 12_400_000)
        XCTAssertEqual(snapshot.issue, .init(kind: .unreachable, provider: "Claude Code"))
        XCTAssertTrue(snapshot.showingSavedUsage)
        XCTAssertTrue(snapshot.isStale(at: now, lowPower: true))
    }

    func testEmptyProofWritesTheStartTrackingState() throws {
        let (snapshot, _) = try publishedProof("empty")
        XCTAssertEqual(snapshot, .empty)
    }

    func testUnknownProofStateDoesNotReplaceNormalUsage() throws {
        let (snapshot, now) = try publishedProof("unknown")
        XCTAssertEqual(snapshot.usage?.todayTokens, 120_000)
        XCTAssertNil(snapshot.issue)
        XCTAssertFalse(snapshot.isStale(at: now, lowPower: false))
    }

    func testReleaseIgnoresEveryWidgetProofArgument() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AIUsageDashboardApp/Core/Widget/WidgetSnapshot.swift")
        let main = directory.appendingPathComponent("main.swift")
        try """
        import Foundation
        for state in ["live", "stale", "failure", "empty"] {
            UserDefaults.standard.setVolatileDomain(
                ["TokeiWidgetProofState": state], forName: UserDefaults.argumentDomain
            )
            precondition(WidgetSnapshot.proofSnapshot(now: Date()) == nil, state)
        }
        print("PASS Release ignores all four widget proof arguments")
        """.write(to: main, atomically: true, encoding: .utf8)
        let executable = directory.appendingPathComponent("release-proof-test")
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        // No DEBUG condition: compile the actual shared source as Release does.
        compiler.arguments = ["swiftc", "-O", source.path, main.path, "-o", executable.path]
        try compiler.run()
        compiler.waitUntilExit()
        XCTAssertEqual(compiler.terminationStatus, 0)
        guard compiler.terminationStatus == 0 else { return }
        let runner = Process()
        runner.executableURL = executable
        try runner.run()
        runner.waitUntilExit()
        XCTAssertEqual(runner.terminationStatus, 0)
    }

    /// Exercise the projection and the exact encoder/decoder used across the app-group boundary.
    private func publishedProof(_ state: String) throws -> (WidgetSnapshot, Date) {
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        var proofArguments = arguments
        proofArguments["TokeiWidgetProofState"] = state
        defaults.setVolatileDomain(proofArguments, forName: UserDefaults.argumentDomain)
        let now = Date(timeIntervalSince1970: 1_794_582_000)
        let day = Calendar.current.startOfDay(for: now)
        let snapshot = WidgetSnapshot.make(
            from: [provider(.claudeCode, name: "Claude Code", tokens: 120_000, at: now, day: day)],
            hidden: [], previous: nil, showingSaved: false, now: now
        )
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(WidgetSnapshot.filename)
        try snapshot.write(to: file)
        return (WidgetSnapshot.read(from: file), now)
    }

    func testDevAppAndWidgetUseTheSameAppGroup() throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let paths = ["HostDev.entitlements", "Widget.entitlements"]
        for path in paths {
            let data = try Data(contentsOf: project.appendingPathComponent("AIUsageDashboardWidgets/\(path)"))
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            XCTAssertEqual(plist?["com.apple.security.application-groups"] as? [String], [WidgetSnapshot.appGroup])
        }
    }

    func testCachedUsageAgesAndStopsClaimingEarlierDaysAsToday() throws {
        let now = Date(timeIntervalSinceReferenceDate: 0)
        let hour: TimeInterval = 3600
        let calendar = Calendar(identifier: .gregorian)
        let reading = WidgetSnapshot.Usage(
            todayTokens: 120_000, todayUSD: 1.25, sevenDayTokens: [15, 25, 35, 45, 55, 65, 120_000],
            topModel: "claude-sonnet-4-6", isEstimated: true, observedAt: now, day: calendar.startOfDay(for: now)
        )
        let snapshot = WidgetSnapshot(usage: reading, issue: nil, showingSavedUsage: false)

        XCTAssertFalse(snapshot.isStale(at: now.addingTimeInterval(299), lowPower: false))
        XCTAssertTrue(snapshot.isStale(at: now.addingTimeInterval(300), lowPower: false))
        XCTAssertFalse(snapshot.isStale(at: now.addingTimeInterval(300), lowPower: true))
        XCTAssertTrue(snapshot.isStale(at: now.addingTimeInterval(1800), lowPower: true))
        XCTAssertEqual(snapshot.usage?.todayTokens, 120_000)

        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: reading.day))
        XCTAssertTrue(snapshot.isUsageDay(at: tomorrow.addingTimeInterval(-hour), calendar: calendar))
        XCTAssertFalse(snapshot.isUsageDay(at: tomorrow, calendar: calendar))
    }

    func testSharedCacheDistinguishesEmptyFromReadFailureAndRoundTrips() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(WidgetSnapshot.filename)
        XCTAssertEqual(WidgetSnapshot.read(from: file), .empty)
        XCTAssertEqual(WidgetSnapshot.read(from: nil), .unavailable)

        let usage = WidgetSnapshot.Usage(
            todayTokens: 120_000, todayUSD: nil, sevenDayTokens: nil, topModel: nil,
            isEstimated: false, observedAt: .distantPast, day: .distantPast
        )
        let snapshot = WidgetSnapshot(
            usage: usage, issue: .init(kind: .unreachable, provider: "Claude Code"), showingSavedUsage: true
        )
        try snapshot.write(to: file)
        XCTAssertEqual(WidgetSnapshot.read(from: file), snapshot)
        XCTAssertTrue(snapshot.isStale(at: .distantPast, lowPower: false))
        try Data("broken".utf8).write(to: file)
        XCTAssertEqual(WidgetSnapshot.read(from: file), .unavailable)
    }

    func testProjectionUsesVisibleUsageAndCarriesItThroughAFailedRefresh() throws {
        let day = Calendar.current.startOfDay(for: Date())
        let now = day.addingTimeInterval(3600)
        let claude = provider(.claudeCode, name: "Claude Code", tokens: 120_000, at: now, day: day)
        let codex = provider(.codex, name: "Codex", tokens: 920_000, at: now, day: day)
        let fresh = WidgetSnapshot.make(
            from: [claude, codex], hidden: [.codex], previous: nil, showingSaved: false, now: now
        )
        XCTAssertEqual(fresh.usage?.todayTokens, 120_000)
        XCTAssertEqual(fresh.usage?.sevenDayTokens, [0, 0, 0, 0, 0, 0, 120_000])
        XCTAssertEqual(fresh.usage?.topModel, "claude-sonnet-4-6")
        XCTAssertGreaterThan(try XCTUnwrap(fresh.usage?.todayUSD), 0)
        XCTAssertFalse(try XCTUnwrap(fresh.usage?.isEstimated))
        XCTAssertTrue(fresh.needsImmediateReload(after: nil))

        let offline = ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude Code", authStatus: .error,
            todayUsage: .unavailable, weekUsage: .unavailable
        )
        let retained = WidgetSnapshot.make(
            from: [offline, codex], hidden: [.codex], previous: fresh,
            showingSaved: false, now: now.addingTimeInterval(1)
        )
        XCTAssertEqual(retained.usage, fresh.usage)
        XCTAssertTrue(retained.isStale(at: now, lowPower: false))
        XCTAssertEqual(retained.issue, .init(kind: .unreachable, provider: "Claude Code"))
        XCTAssertTrue(retained.needsImmediateReload(after: fresh))

        let hidden = WidgetSnapshot.make(
            from: [offline, codex], hidden: [.claudeCode, .codex], previous: retained, showingSaved: false, now: now
        )
        XCTAssertNil(hidden.usage)
        XCTAssertNil(hidden.issue)
        XCTAssertTrue(hidden.needsImmediateReload(after: retained))
        let recovered = WidgetSnapshot.make(
            from: [claude, codex], hidden: [.codex], previous: retained, showingSaved: false, now: now
        )
        XCTAssertEqual(recovered, fresh)
        XCTAssertTrue(recovered.needsImmediateReload(after: retained))

        let updatedClaude = provider(.claudeCode, name: "Claude Code", tokens: 130_000, at: now, day: day)
        let updated = WidgetSnapshot.make(
            from: [updatedClaude, codex], hidden: [.codex], previous: fresh, showingSaved: false, now: now
        )
        XCTAssertEqual(updated.usage?.todayTokens, 130_000)
        XCTAssertFalse(updated.needsImmediateReload(after: fresh))
    }

    func testSavedValuesShowStaleImmediatelyAndKeepTheirDay() throws {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(1)
        let lastNight = now.addingTimeInterval(-120)
        let yesterday = Calendar.current.startOfDay(for: lastNight)
        let claude = provider(.claudeCode, name: "Claude Code", tokens: 93_000, at: lastNight, day: yesterday)
        let unconfigured = ProviderSnapshot(
            providerID: .codex, displayName: "Codex", authStatus: .unknown,
            todayUsage: .unavailable, weekUsage: .unavailable, lastSyncedAt: now
        )
        let restored = WidgetSnapshot.make(
            from: [claude, unconfigured], hidden: [], previous: nil, showingSaved: true, now: now
        )
        XCTAssertTrue(restored.isStale(at: now, lowPower: false))
        XCTAssertEqual(restored.usage?.observedAt, lastNight)
        XCTAssertFalse(restored.isUsageDay(at: now))
        XCTAssertEqual(restored.usage?.todayTokens, 93_000)
    }

    func testPersistentFailureDoesNotFreezeOtherProvidersUsage() {
        let day = Calendar.current.startOfDay(for: Date())
        let now = day.addingTimeInterval(3600)
        let claude = provider(.claudeCode, name: "Claude Code", tokens: 120_000, at: now, day: day)
        let codex = provider(.codex, name: "Codex", tokens: 920_000, at: now, day: day)
        let previous = WidgetSnapshot.make(
            from: [claude, codex], hidden: [], previous: nil, showingSaved: false, now: now
        )
        let offline = ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude Code", authStatus: .error,
            todayUsage: .unavailable, weekUsage: .unavailable
        )
        let later = now.addingTimeInterval(1801)
        let active = provider(.codex, name: "Codex", tokens: 1_100_000, at: later, day: day)
        let partial = WidgetSnapshot.make(
            from: [offline, active], hidden: [], previous: previous, showingSaved: false, now: later
        )
        XCTAssertEqual(partial.usage?.todayTokens, 1_100_000)
        XCTAssertEqual(partial.issue, .init(kind: .unreachable, provider: "Claude Code"))

        let next = later.addingTimeInterval(60)
        let updated = provider(.codex, name: "Codex", tokens: 1_200_000, at: next, day: day)
        let updatedPartial = WidgetSnapshot.make(
            from: [offline, updated], hidden: [], previous: partial, showingSaved: false, now: next
        )
        XCTAssertEqual(updatedPartial.usage?.todayTokens, 1_200_000)
        XCTAssertFalse(updatedPartial.showingSavedUsage)

        let fullyOffline = WidgetSnapshot.make(
            from: [offline], hidden: [], previous: previous, showingSaved: false, now: later
        )
        XCTAssertEqual(fullyOffline.usage, previous.usage)
        XCTAssertTrue(fullyOffline.isStale(at: later, lowPower: true))
    }

    private func provider(_ id: ProviderID, name: String, tokens: Int, at date: Date, day: Date) -> ProviderSnapshot {
        let usage = TokenUsage(inputTokens: tokens, confidence: .localParsed)
        return ProviderSnapshot(
            providerID: id, displayName: name, authStatus: .authenticated,
            todayUsage: usage, weekUsage: usage, lastSyncedAt: date,
            dailyTotals: [day: tokens], dailyModelUsage: [day: ["claude-sonnet-4-6": usage]]
        )
    }
}
