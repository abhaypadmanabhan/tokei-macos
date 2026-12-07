import XCTest

/// A second generic focus target replaces the native Button accessibility role with AXUnknown.
/// Keep the keyboard modifier attached to the Button's own focus target.
final class KeyboardAccessibilityTests: XCTestCase {
    func testKeyboardActionKeepsTheNativeButtonFocusTarget() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AIUsageDashboardApp")
        let source = try String(
            contentsOf: app.appendingPathComponent("UI/Components/KeyboardActivation.swift"), encoding: .utf8
        )
        XCTAssertFalse(source.contains(".focusable("), "a Button already owns its native focus target")
    }
}
