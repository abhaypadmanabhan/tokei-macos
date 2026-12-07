import XCTest
@testable import AIUsageDashboardCore

@MainActor
final class FailureFreshnessTests: XCTestCase {
    func testMissingTodayCountIsUnknownAfterFailedRefresh() {
        let model = DashboardViewModel()
        model.snapshots = [ProviderSnapshot(
            providerID: .codex, displayName: "Codex", authStatus: .error,
            todayUsage: .unavailable, weekUsage: .unavailable
        )]
        XCTAssertTrue(model.todayIsUnknown, "An absent count must never be shown as zero")
    }
}
