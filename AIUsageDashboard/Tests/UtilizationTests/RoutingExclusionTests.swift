import XCTest
@testable import AIUsageDashboardCore

final class RoutingExclusionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private var snapshots: [ProviderSnapshot] {
        [ProviderID.codex, .claudeCode, .cursor].enumerated().map { index, id in
            ProviderSnapshot(providerID: id, displayName: id.rawValue, authStatus: .authenticated,
                             quotaWindows: [QuotaWindow(providerID: id, type: .fiveHour,
                                used: Double(20 + index * 10), limit: 100,
                                resetAt: now.addingTimeInterval(600), confidence: .providerReported,
                                source: "fixture", observedAt: now)],
                             todayUsage: .unavailable, weekUsage: .unavailable)
        }
    }

    func testExclusionRemovesRowsAndUnknownsPreservingOtherOrder() {
        let original = RoutePlan.make(snapshots: snapshots, now: now)
        let filtered = RoutePlan.make(snapshots: snapshots, now: now, excludedProviders: [.codex])
        XCTAssertEqual(filtered.rows, original.rows.filter { $0.providerID != .codex })
        let stale = ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
                                     quotaWindows: [QuotaWindow(providerID: .codex, type: .weekly,
                                        used: 20, limit: 100, resetAt: now.addingTimeInterval(600),
                                        confidence: .providerReported, source: "fixture",
                                        observedAt: now.addingTimeInterval(-86_400))],
                                     todayUsage: .unavailable, weekUsage: .unavailable)
        XCTAssertTrue(RoutePlan.make(snapshots: [stale], now: now,
                                     excludedProviders: [.codex]).unknown.isEmpty)
        let none = RoutePlan.make(snapshots: snapshots, now: now, excludedProviders: Set(ProviderID.allCases))
        XCTAssertTrue(none.rows.isEmpty)
        XCTAssertTrue(none.unknown.isEmpty)
        XCTAssertNil(none.recommendation)
        XCTAssertEqual(RouteSuggestion.make(none, now: now).state, .none)
    }

    func testBriefingOmitsExcludedProviderAndPreservesOtherOrder() throws {
        let original = MorningBriefing.candidates(snapshots: snapshots, now: now)
        let filtered = MorningBriefing.candidates(snapshots: snapshots, now: now, excludedProviders: [.codex])
        XCTAssertEqual(filtered, original.filter { $0.providerID != .codex })
        let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: snapshots, now: now, excludedProviders: [.codex]))
        XCTAssertFalse(briefing.body.contains("Codex"))
        XCTAssertNil(MorningBriefing.make(snapshots: snapshots, now: now, excludedProviders: Set(ProviderID.allCases)))
    }

    func testSavedUnexpiredSkipExcludesProvider() throws {
        let suite = "routing-skip-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["codex": Date().addingTimeInterval(600).timeIntervalSince1970],
                     forKey: "routingSkippedProviderUntil")
        XCTAssertEqual(RoutingPreferences.excludedProviders(in: defaults), [.codex],
                       "saved=\(String(describing: defaults.object(forKey: RoutingPreferences.skippedProvidersKey))) "
                       + "now=\(Date().timeIntervalSince1970)")
    }

    func testSkipExpiresAtLocalMidnightAndUndoKeepsPermanentOptOut() throws {
        let suite = "routing-skip-clock-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        // DST starts on this day: midnight to midnight is 23 hours.
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-03-14T08:00:00Z"))
        let midnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-03-15T07:00:00Z"))
        RoutingPreferences.skipToday(.codex, in: defaults, now: start, calendar: calendar)
        RoutingPreferences.save([.cursor], in: defaults)
        XCTAssertEqual(RoutingPreferences.excludedProviders(in: defaults, now: start), [.codex, .cursor])
        XCTAssertEqual(RoutingPreferences.permanentExcludedProviders(in: defaults), [.cursor])
        XCTAssertEqual(RoutingPreferences.excludedProviders(in: defaults, now: midnight.addingTimeInterval(-1)),
                       [.codex, .cursor])
        XCTAssertEqual(RoutingPreferences.excludedProviders(in: defaults, now: midnight), [.cursor])
        RoutingPreferences.skipToday(.cursor, in: defaults, now: start, calendar: calendar)
        RoutingPreferences.undoSkip(.cursor, in: defaults)
        XCTAssertEqual(RoutingPreferences.excludedProviders(in: defaults, now: start), [.codex, .cursor])
        RoutingPreferences.undoSkip(.codex, in: defaults)
        XCTAssertEqual(RoutingPreferences.excludedProviders(in: defaults, now: start), [.cursor])
    }

    func testTimezoneChangeKeepsExistingDeadlineAndNewSkipUsesNewZone() throws {
        let suite = "routing-skip-zone-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-01T20:00:00Z"))
        RoutingPreferences.skipToday(.codex, in: defaults, now: start, calendar: calendar)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        RoutingPreferences.skipToday(.cursor, in: defaults, now: start, calendar: calendar)
        let laMidnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-02T08:00:00Z"))
        XCTAssertEqual(RoutingPreferences.excludedProviders(in: defaults, now: laMidnight), [.cursor])
        let tokyoMidnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-02T15:00:00Z"))
        XCTAssertTrue(RoutingPreferences.excludedProviders(in: defaults, now: tokyoMidnight).isEmpty)
    }

    func testSkipsRemoveRoutingAndWasteButKeepSnapshotUsageAndQuota() throws {
        let suite = "routing-skip-surfaces-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = RoutePlan.make(snapshots: snapshots, now: now)
        let first = try XCTUnwrap(original.recommendation?.providerID)
        RoutingPreferences.skipToday(first, in: defaults, now: now)
        let excluded = RoutingPreferences.excludedProviders(in: defaults, now: now)
        let result = AgentSnapshotWriter.buildSnapshot(from: snapshots, generatedAt: now,
            burn: nil, quotaSamples: [], excludedProviders: excluded)
        XCTAssertEqual(result.providers.count, snapshots.count)
        XCTAssertEqual(result.providers.first { $0.id == first.rawValue }?.windows.count,
                       snapshots.first { $0.providerID == first }?.quotaWindows.count)
        XCTAssertEqual(RoutePlan.make(snapshots: snapshots, now: now, excludedProviders: excluded).rows,
                       original.rows.filter { $0.providerID != first })
        XCTAssertEqual(MorningBriefing.candidates(snapshots: snapshots, now: now, excludedProviders: excluded),
                       MorningBriefing.candidates(snapshots: snapshots, now: now).filter { $0.providerID != first })
        for provider in snapshots.map(\.providerID) {
            RoutingPreferences.skipToday(provider, in: defaults, now: now)
        }
        let all = RoutingPreferences.excludedProviders(in: defaults, now: now)
        let plan = RoutePlan.make(snapshots: snapshots, now: now, excludedProviders: all)
        XCTAssertNil(plan.recommendation)
        XCTAssertEqual(RouteSuggestion.make(plan, now: now).state, .none)
        XCTAssertNil(MorningBriefing.make(snapshots: snapshots, now: now, excludedProviders: all))
    }

    func testCorruptSkipsAreIgnoredAndDemoChangesStayVolatile() throws {
        let suite = "routing-skip-corrupt-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        RoutingPreferences.save([.cursor], in: defaults)
        let corrupt: [Any] = ["broken", ["codex": "tomorrow"],
                              ["unknown": now.addingTimeInterval(600).timeIntervalSince1970]]
        for value in corrupt {
            defaults.set(value, forKey: RoutingPreferences.skippedProvidersKey)
            XCTAssertEqual(RoutingPreferences.excludedProviders(in: defaults, now: now), [.cursor])
        }
        defaults.removeObject(forKey: RoutingPreferences.skippedProvidersKey)
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        defaults.setVolatileDomain([RoutingPreferences.skippedProvidersKey: [String: Double]()],
                                  forName: UserDefaults.argumentDomain)
        RoutingPreferences.skipToday(.codex, in: defaults, now: now)
        XCTAssertEqual(RoutingPreferences.excludedProviders(in: defaults, now: now), [.codex, .cursor])
        XCTAssertNil(defaults.persistentDomain(forName: suite)?[RoutingPreferences.skippedProvidersKey])
        RoutingPreferences.undoSkip(.codex, in: defaults)
        XCTAssertEqual(RoutingPreferences.excludedProviders(in: defaults, now: now), [.cursor])
    }

    func testPreferenceDefaultsOnAndPersistsOneSet() throws {
        let suite = "routing-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(RoutingPreferences.excludedProviders(in: defaults).isEmpty)
        RoutingPreferences.save([.codex, .cursor], in: defaults)
        XCTAssertEqual(RoutingPreferences.excludedProviders(in: defaults), [.codex, .cursor])
        RoutingPreferences.save([.cursor], in: defaults)
        XCTAssertEqual(RoutingPreferences.excludedProviders(in: defaults), [.cursor])
    }
}
