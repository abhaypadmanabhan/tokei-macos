import XCTest

final class MenuBarDisplayModeAccessibilityTests: XCTestCase {
    func testSettingsSegmentsSpeakTheirFullNames() {
        XCTAssertEqual(MenuBarDisplayMode.todayTokens.accessibilityTitle, "Today's tokens")
        XCTAssertEqual(MenuBarDisplayMode.tightestPercent.accessibilityTitle, "Tightest quota percent")
        XCTAssertEqual(MenuBarDisplayMode.lifetime.accessibilityTitle, "All-time tokens")
        XCTAssertEqual(MenuBarDisplayMode.iconOnly.accessibilityTitle, "Icon only")
    }

    func testCompactTitlesAndStoredValuesStayUnchanged() {
        XCTAssertEqual(MenuBarDisplayMode.allCases.map(\.title), ["Today", "Quota", "All-time", "Icon"])
        XCTAssertEqual(
            MenuBarDisplayMode.allCases.map(\.rawValue), ["todayTokens", "tightestPercent", "lifetime", "iconOnly"]
        )
    }
}
