import XCTest
@testable import AIUsageDashboardCore

final class OverviewPlanManagementTests: XCTestCase {
    func testEveryPlanPageUsesHTTPSAndFixedProviderHostWithoutAccountData() throws {
        let allowedHosts: Set<String> = ["chatgpt.com", "claude.ai"]
        var mapped: Set<ProviderID> = []
        for provider in ProviderID.allCases {
            let notice = OverviewCapacity.LowUseNotice(providerID: provider,
                providerName: "Private account label", sentence: "A low-use fact")
            guard let url = notice.managePlanURL else { continue }
            mapped.insert(provider)
            XCTAssertEqual(url.scheme, "https")
            XCTAssertTrue(allowedHosts.contains(try XCTUnwrap(url.host)))
            XCTAssertNil(url.query)
            XCTAssertNil(url.user)
            XCTAssertNil(url.password)
            XCTAssertNil(url.port)
            XCTAssertFalse(url.absoluteString.contains("Private"))
            if provider == .claudeCode {
                XCTAssertEqual(url.absoluteString, "https://claude.ai/settings/billing")
            }
        }
        XCTAssertEqual(mapped, [.codex, .claudeCode])
    }
}
