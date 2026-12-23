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

    func testPopoverFooterKeepsKeyboardAndSpokenActions() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AIUsageDashboardApp/UI/MenuBar")
        let source = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("MenuBarView") }
            .map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        XCTAssertTrue(source.contains(".keyboardActivation(action: openDashboard)"))
        XCTAssertTrue(source.contains(".keyboardShortcut(\"q\")"))
        XCTAssertTrue(source.contains(".accessibilityLabel(\"Quit Tokei\")"))
        XCTAssertTrue(source.contains(".accessibilityValue(\"Opens the dashboard\")"))
    }
}
