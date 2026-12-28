import XCTest
@testable import AIUsageDashboardCore

final class DemoMorningProofTests: XCTestCase {
    @MainActor
    func testUnreadableProofPreservesOfflineLaunchArguments() async {
        let store = UserDefaults.standard
        let before = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        var arguments = before
        arguments["TokeiProofFixture"] = "demo"
        arguments["TokeiProofMorning"] = "YES"
        arguments["TokeiProofMorningUnreadable"] = "YES"
        arguments["TokeiProofMorningOffline"] = "YES"
        store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        XCTAssertTrue(store.bool(forKey: "TokeiProofMorningOffline"), "The launch value must parse before the proof")

        await DemoFixture.showMorningProofIfRequested(samples: [])

        XCTAssertTrue(store.bool(forKey: "TokeiProofMorningOffline"), "Isolated defaults must preserve launch flags")
        XCTAssertTrue(store.bool(forKey: "TokeiProofMorningUnreadable"))
        XCTAssertTrue(DemoFixture.isActive, "The proof must keep the app in demo mode")
    }
}
