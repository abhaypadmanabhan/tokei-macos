import XCTest
@testable import AIUsageDashboardCore

final class AntigravityRealLogsSmokeTests: XCTestCase {
    func testLocalConversationUsageSurvivesOfflineRefresh() async throws {
        try requireRealLogsOptIn()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ANTIGRAVITY_DATA_DIR"]?.isEmpty == false,
                          "Point ANTIGRAVITY_DATA_DIR at profiles with completed turns")
        let parser = AntigravityConversationParser()
        let installed = await parser.hasLocalHistory()
        try XCTSkipUnless(installed, "No local Antigravity conversations")
        let first = await parser.parse()
        let second = await parser.parse()
        XCTAssertGreaterThan(first.lifetime.totalTokens ?? 0, 0)
        XCTAssertEqual(first.lifetime.totalTokens, second.lifetime.totalTokens)
        XCTAssertFalse(first.dailyTotals.isEmpty)
    }

    func testLiveStateDatabaseParsesPlanAndCreditsWhenPresent() async throws {
        try requireRealLogsOptIn()

        let stateDB = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Antigravity/User/globalStorage/state.vscdb")
        guard FileManager.default.fileExists(atPath: stateDB.path) else {
            throw XCTSkip("Antigravity state database not present on this machine")
        }

        let parsed = await AntigravityStateDBParser().parse(stateDatabaseURL: stateDB)

        XCTAssertFalse(parsed.planName?.isEmpty ?? true)
        XCTAssertGreaterThanOrEqual(parsed.availableCredits ?? -1, 0)
    }
}
