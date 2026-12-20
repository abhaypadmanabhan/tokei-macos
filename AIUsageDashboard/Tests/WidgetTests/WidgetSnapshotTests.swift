import XCTest
@testable import AIUsageDashboardCore

final class WidgetSnapshotTests: XCTestCase {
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

    func testWasteSentenceFreshnessExclusionsAndLegacyJSON() throws {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func snapshot(age: TimeInterval = 0, used: Double = 45) -> ProviderSnapshot {
            let window = QuotaWindow(providerID: .codex, type: .weekly, used: used, limit: 100,
                                     resetAt: now.addingTimeInterval(86_400), confidence: .providerReported,
                                     source: "fixture", observedAt: now.addingTimeInterval(-age))
            return ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
                                    quotaWindows: [window], todayUsage: .unavailable, weekUsage: .unavailable)
        }
        func project(_ input: [ProviderSnapshot], saved: Bool = false,
                     excluded: Set<ProviderID> = []) -> WidgetSnapshot {
            WidgetSnapshot.make(from: input, hidden: [], previous: nil, showingSaved: saved,
                                now: now, excludedProviders: excluded)
        }
        let fresh = project([snapshot()])
        XCTAssertEqual(fresh.wasteSentence, MorningBriefing.make(snapshots: [snapshot()], now: now)?.wasteSentence)
        XCTAssertNotNil(fresh.wasteSentence(at: now))
        XCTAssertNil(fresh.wasteSentence(at: now.addingTimeInterval(1800)))
        XCTAssertNil(project([snapshot(age: 1800)]).wasteSentence)
        XCTAssertNil(project([snapshot(used: 61)]).wasteSentence)
        XCTAssertNil(project([snapshot()], saved: true).wasteSentence)
        XCTAssertNil(project([snapshot()], excluded: [.codex]).wasteSentence)
        XCTAssertTrue(project([snapshot()], excluded: [.codex]).needsImmediateReload(after: fresh))
        let data = try JSONEncoder().encode(fresh)
        XCTAssertEqual(try JSONDecoder().decode(WidgetSnapshot.self, from: data), fresh)
        let legacy = Data(#"{"showingSavedUsage":false,"hiddenProviders":[]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(WidgetSnapshot.self, from: legacy).wasteSentence)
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
