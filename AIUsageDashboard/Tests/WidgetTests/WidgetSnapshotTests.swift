import XCTest
@testable import AIUsageDashboardCore

final class WidgetSnapshotTests: XCTestCase {
    func testShippedAppAndWidgetUseTheDeveloperTeamAppGroup() throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let paths = ["AIUsageDashboardApp/Tokei.entitlements", "AIUsageDashboardWidgets/Widget.entitlements"]
        for path in paths {
            let data = try Data(contentsOf: project.appendingPathComponent(path))
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            XCTAssertEqual(plist?["com.apple.security.application-groups"] as? [String], [WidgetSnapshot.appGroup])
        }
        XCTAssertEqual(WidgetSnapshot.appGroup, "A47GG9FV27.ai.padzy.tokei")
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

        let hidden = WidgetSnapshot.make(
            from: [offline, codex], hidden: [.claudeCode, .codex], previous: retained, showingSaved: false, now: now
        )
        XCTAssertNil(hidden.usage)
        XCTAssertNil(hidden.issue)
        let recovered = WidgetSnapshot.make(
            from: [claude, codex], hidden: [.codex], previous: retained, showingSaved: false, now: now
        )
        XCTAssertEqual(recovered, fresh)
    }

    func testSavedValuesShowStaleImmediatelyAndKeepTheirDay() throws {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(1)
        let lastNight = now.addingTimeInterval(-120)
        let yesterday = Calendar.current.startOfDay(for: lastNight)
        let claude = provider(.claudeCode, name: "Claude Code", tokens: 93_000, at: lastNight, day: yesterday)
        let restored = WidgetSnapshot.make(
            from: [claude], hidden: [], previous: nil, showingSaved: true, now: now
        )
        XCTAssertTrue(restored.isStale(at: now, lowPower: false))
        XCTAssertEqual(restored.usage?.observedAt, lastNight)
        XCTAssertFalse(restored.isUsageDay(at: now))
        XCTAssertEqual(restored.usage?.todayTokens, 93_000)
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
