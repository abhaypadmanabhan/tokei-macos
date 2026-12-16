import XCTest
@testable import AIUsageDashboardCore

final class NotificationResponseTests: XCTestCase {
    func testMorningAndBurnResponsesOpenOverview() {
        XCTAssertEqual(NotificationDestination.destination(for: "morning_demo-window"), .overview)
        XCTAssertEqual(NotificationDestination.destination(for: "burn_demo-window"), .overview)
    }

    func testUnknownResponseDoesNotNavigate() {
        XCTAssertNil(NotificationDestination.destination(for: "unknown_demo-window"))
        XCTAssertNil(NotificationDestination.destination(for: ""))
    }
}
