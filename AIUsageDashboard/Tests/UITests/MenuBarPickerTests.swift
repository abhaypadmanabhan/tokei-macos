import XCTest

final class MenuBarPickerTests: XCTestCase {
    func testVisibleLabelsAreShortAndOrdered() {
        XCTAssertEqual(MenuBarDisplayMode.allCases.map(\.title), ["Today", "Quota", "All-time", "Icon"])
    }

    func testStoredChoicesRemainCompatible() {
        XCTAssertEqual(MenuBarDisplayMode.storageKey, "menuBarDisplayMode")
        let savedValues = ["todayTokens", "tightestPercent", "lifetime", "iconOnly"]
        XCTAssertEqual(MenuBarDisplayMode.allCases.map(\.rawValue), savedValues)
        XCTAssertEqual(savedValues.compactMap(MenuBarDisplayMode.init(rawValue:)), MenuBarDisplayMode.allCases)
    }

    /// Per-label shrinking caused the longer options to render smaller than Icon.
    /// Keep the picker on one shared font without individual scaling overrides.
    func testPickerUsesOneFontWithoutPerLabelShrinking() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AIUsageDashboardApp/UI/Settings/SettingsDrawer.swift")
        let contents = try String(contentsOf: source, encoding: .utf8)
        let start = try XCTUnwrap(contents.range(of: "private var menuBarSegments: some View {"))
        let end = try XCTUnwrap(contents.range(of: "// MARK: Version", range: start.upperBound..<contents.endIndex))
        let picker = String(contents[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(picker.contains("Text(mode.title)"))
        XCTAssertEqual(picker.components(separatedBy: ".font(").count - 1, 1)
        XCTAssertFalse(picker.contains(".minimumScaleFactor("), "every option must retain the same font size")
    }

    func testPopoverToggleKeepsBothMetricChoices() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AIUsageDashboardApp/UI/MenuBar")
        let source = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("MenuBarView") }
            .map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")

    }
}
