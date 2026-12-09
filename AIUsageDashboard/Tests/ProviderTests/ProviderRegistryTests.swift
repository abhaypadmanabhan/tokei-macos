import XCTest
@testable import AIUsageDashboardCore

final class ProviderRegistryTests: XCTestCase {
    func testDefaultCursorHasOnlineUsageClient() async throws {
        let providers = await ProviderRegistry.default().providers
        let cursor = try XCTUnwrap(providers.first { $0.id == .cursor })
        let client = try XCTUnwrap(Mirror(reflecting: cursor).children.first { $0.label == "usageClient" })
        XCTAssertFalse(Mirror(reflecting: client.value).children.isEmpty,
                       "Default Cursor provider must have an online usage client")
    }

    func testDefaultProviderDataClientsAreWired() async {
        // Gemini has no supported subscription-quota source; injection is only for tests.
        let intentionallyAbsent: Set<String> = ["gemini.quotaClient"]
        var absent: Set<String> = []
        let providers = await ProviderRegistry.default().providers
        for provider in providers {
            for property in Mirror(reflecting: provider).children {
                guard let name = property.label else { continue }
                let typeName = String(reflecting: type(of: property.value))
                let isDataClient = typeName.contains("Client")
                    || ["client", "parser", "discoverer"].contains(where: name.lowercased().hasSuffix)
                guard isDataClient else { continue }
                let value = Mirror(reflecting: property.value)
                guard value.displayStyle == .optional, value.children.isEmpty else { continue }
                let key = "\(provider.id.rawValue).\(name)"
                absent.insert(key)
                XCTAssertTrue(intentionallyAbsent.contains(key), "Default provider data client is nil: \(key)")
            }
        }
        XCTAssertEqual(absent, intentionallyAbsent, "Keep the intentional-nil allowlist exact")
    }

    func testDefaultRegistryContainsEveryProviderExactlyOnce() async {
        let providers = await ProviderRegistry.default().providers
        XCTAssertEqual(providers.map(\.id).sorted { $0.rawValue < $1.rawValue },
                       ProviderID.allCases.sorted { $0.rawValue < $1.rawValue })
    }
}
