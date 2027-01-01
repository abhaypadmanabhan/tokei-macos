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
        XCTAssertEqual(RoutingPreferences.excludedProviders(in: defaults), [.codex])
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
