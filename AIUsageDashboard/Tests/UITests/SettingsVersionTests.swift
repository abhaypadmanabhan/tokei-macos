import Foundation
import XCTest

final class SettingsVersionTests: XCTestCase {
    func testSettingsUsesBundleVersionWithoutHardcodedFallback() throws {
        let settings = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AIUsageDashboardApp/UI/Settings/SettingsDrawer.swift")
        let source = try String(contentsOf: settings, encoding: .utf8)

        XCTAssertTrue(source.contains("Bundle.main"))
        XCTAssertTrue(source.contains("\"CFBundleShortVersionString\""))
        XCTAssertNil(
            source.range(of: #""[^"\n]*\b\d+\.\d+\.\d+\b[^"\n]*""#, options: .regularExpression),
            "Settings must not display a fixed app version when bundle metadata is missing"
        )
    }
}
