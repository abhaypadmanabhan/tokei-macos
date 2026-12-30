import XCTest
@testable import AIUsageDashboardCore

final class StoppedAppAdviceTests: XCTestCase {
    func testStaleAdviceIncludesLastReadingAge() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = AgentSnapshot(generatedAt: now.addingTimeInterval(-7 * 86_400),
                                     providers: [], aggregateUtilizationPercent: nil, recommendation: nil)
        let output = RouteFormatting.output(snapshot, now: now)
        XCTAssertEqual(output.status, "unavailable")
        XCTAssertEqual(output.exitCode, 69)
        XCTAssertTrue(output.advice.contains("Last reading: 7 days ago."), output.advice)
    }
}
