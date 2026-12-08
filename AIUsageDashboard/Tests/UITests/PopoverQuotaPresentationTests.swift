import XCTest
@testable import AIUsageDashboardCore

final class PopoverQuotaPresentationTests: XCTestCase {
    private var app: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("AIUsageDashboardApp")
    }

    func testPopoverEmitsOneQuotaReadingFromItsRouteRecommendation() throws {
        let now = Date(timeIntervalSince1970: 1_794_582_000)
        let snapshots = DemoFixture.snapshots(now: now)
        let suggestion = RouteSuggestion.make(
            RoutePlan.make(snapshots: snapshots, now: now), snapshots: snapshots, now: now
        )
        XCTAssertEqual(suggestion.target, .codex)
        XCTAssertTrue(suggestion.detail.contains("64% left"), suggestion.detail)
        XCTAssertEqual(suggestion.detail.components(separatedBy: "%").count - 1, 1)
        let menu = try String(contentsOf: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"), encoding: .utf8)
        XCTAssertFalse(menu.contains("Text(\"Tightest quota\")"),
                       "The route is the quota reading; do not repeat a second summary percentage")
        XCTAssertEqual(menu.components(separatedBy: "RouteNextView(").count - 1, 1)
        XCTAssertFalse(menu.contains("PaceLine("),
                       "Removing the duplicate reading also removes its orphaned pace and owner block")
        XCTAssertTrue(menu.contains("Text(\"Plan value\")"))
    }

    func testPopoverSpokenQuotaAndBaselineUsePercentLeft() throws {
        let menu = try String(contentsOf: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"), encoding: .utf8)
        XCTAssertFalse(menu.contains("var base = \"tightest quota"))
        XCTAssertTrue(menu.contains("percent left, "))
        XCTAssertTrue(menu.contains("% left\""), "The baseline help must say which direction it measures")
        XCTAssertFalse(menu.contains("last period at"), "Do not switch back to used percent in the same spoken row")
    }
}
