import XCTest
@testable import AIUsageDashboardCore

final class MorningWasteRouteTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func snapshot(_ id: ProviderID, used: Double, reset: TimeInterval = 172_800,
                          type: QuotaWindowType = .weekly, age: TimeInterval = 0,
                          confidence: MetricConfidence = .providerReported) -> ProviderSnapshot {
        ProviderSnapshot(providerID: id, displayName: id.rawValue, authStatus: .authenticated,
                         quotaWindows: [QuotaWindow(providerID: id, type: type, used: used, limit: 100,
                                                     resetAt: now.addingTimeInterval(reset), confidence: confidence,
                                                     source: "fixture", observedAt: now.addingTimeInterval(-age))],
                         todayUsage: .unavailable, weekUsage: .unavailable)
    }

    func testMorningWasteBeatsRoomierPlanAndRespectsSafetyAndExclusions() {
        let waste = snapshot(.gemini, used: 30, reset: 8 * 3_600, type: .daily)
        let roomy = snapshot(.codex, used: 10, reset: 6 * 86_400)
        XCTAssertEqual(MorningBriefing.candidates(snapshots: [waste, roomy], now: now).first?.providerID, .gemini)
        let plan = RoutePlan.make(snapshots: [roomy, waste], now: now)
        XCTAssertEqual(plan.recommendation?.providerID, .gemini)
        XCTAssertTrue(plan.recommendation?.reason.contains("70% unused") == true)
        XCTAssertEqual(RoutePlan.make(snapshots: [waste, roomy], now: now,
                                      excludedProviders: [.gemini]).recommendation?.providerID, .codex)
        let blocked = ProviderSnapshot(
            providerID: .gemini, displayName: "Gemini", authStatus: .authenticated,
            quotaWindows: waste.quotaWindows + snapshot(.gemini, used: 95, reset: 600, type: .session).quotaWindows,
            todayUsage: .unavailable, weekUsage: .unavailable)
        XCTAssertEqual(RoutePlan.make(snapshots: [blocked, roomy], now: now).recommendation?.providerID, .codex)
    }

    func testNoMorningWastePreservesPaceOrderAndStaleWasteIsUnknown() {
        let roomy = snapshot(.codex, used: 10, reset: 6 * 86_400)
        let ordinary = snapshot(.gemini, used: 70, reset: 8 * 3_600, type: .daily)
        XCTAssertTrue(MorningBriefing.candidates(snapshots: [roomy, ordinary], now: now).isEmpty)
        XCTAssertEqual(RoutePlan.make(snapshots: [ordinary, roomy], now: now).recommendation?.providerID, .codex)
        let stale = snapshot(.gemini, used: 40, reset: 8 * 3_600, type: .daily, age: 1_801)
        let plan = RoutePlan.make(snapshots: [stale, roomy], now: now)
        XCTAssertEqual(plan.recommendation?.providerID, .codex)
        XCTAssertEqual(plan.unknown.map(\.providerID), [.gemini])
    }

}
