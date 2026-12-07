import AIUsageDashboardCore
import Foundation
import XCTest

final class SettingsVersionTests: XCTestCase {
    func testReadsShortVersionFromBuiltBundle() throws {
        let bundle = Bundle(for: Self.self)
        let version = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        XCTAssertEqual(AppVersion.display(in: bundle.infoDictionary), version)
    }

    func testPrefersShortVersionOverBuildNumber() {
        let info = ["CFBundleShortVersionString": "8.3.2", "CFBundleVersion": "42"]
        XCTAssertEqual(AppVersion.display(in: info), "8.3.2")
    }

    func testOmitsVersionWhenMetadataIsUnavailable() {
        XCTAssertNil(AppVersion.display(in: nil))
        XCTAssertNil(AppVersion.display(in: ["CFBundleVersion": "42"]))
        XCTAssertNil(AppVersion.display(in: ["CFBundleShortVersionString": ""]))
        XCTAssertNil(AppVersion.display(in: ["CFBundleShortVersionString": 42]))
    }
}
