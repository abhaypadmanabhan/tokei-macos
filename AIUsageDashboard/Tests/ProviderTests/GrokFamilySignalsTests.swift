import XCTest
@testable import AIUsageDashboardCore

final class GrokFamilySignalsTests: XCTestCase {
    func testOnlyJSONBooleansDecideSharingForEveryTier() throws {
        for tier in ["Premium", "Super", "Ultra", "SuperGrok", "X Premium+"] {
            for (raw, expected) in [("true", true), ("false", false)] {
                let body = "{\"subscription_tier\":\"\(tier)\",\"config\":{\"creditUsagePercent\":7,"
                    + "\"isUnifiedBillingUser\":\(raw)}}"
                let summary = try XCTUnwrap(GrokBillingSummary.decode(Data(body.utf8)))
                XCTAssertEqual(summary.isUnifiedPool, expected)
                XCTAssertEqual(summary.quotaWindows(observedAt: nil).first?.bucketKey,
                               expected ? "supergrok_pool" : "grok_build_credits")
            }
            for raw in ["null", "1", "0", "\"true\"", "{}", "[]"] {
                let body = "{\"subscription_tier\":\"\(tier)\",\"config\":{\"creditUsagePercent\":7,"
                    + "\"isUnifiedBillingUser\":\(raw)}}"
                let summary = try XCTUnwrap(GrokBillingSummary.decode(Data(body.utf8)))
                XCTAssertNil(summary.isUnifiedPool, "\(tier): \(raw)")
                XCTAssertEqual(summary.quotaWindows(observedAt: nil).first?.bucketKey, "grok_build_credits")
            }
        }
    }

    func testOtherMembershipNamesNeverTagTheFamilyPool() throws {
        for membership in ["premium", "ultra", "SuperGrok", "X Premium+", "pro"] {
            let body = "{\"membershipType\":\"\(membership)\",\"individualUsage\":{\"plan\":{"
                + "\"totalPercentUsed\":7,\"autoPercentUsed\":5,\"apiPercentUsed\":9}}}"
            let summary = try XCTUnwrap(CursorUsageSummary.decode(Data(body.utf8)))
            XCTAssertEqual(summary.quotaWindows(observedAt: nil).map(\.bucketKey), ["cursor_auto", "cursor_api"])
        }
    }

    func testTierWithoutFlagStaysUnknown() throws {
        let data = Data(#"{"subscription_tier":"SuperGrok","config":{"creditUsagePercent":7}}"#.utf8)
        let summary = try XCTUnwrap(GrokBillingSummary.decode(data))
        XCTAssertNil(summary.isUnifiedPool)
        XCTAssertEqual(summary.quotaWindows(observedAt: nil).first?.bucketKey, "grok_build_credits")
    }

    func testUnknownProviderPublishesOneNeutralInfoLine() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data("{}".utf8).write(to: home.appendingPathComponent("auth.json"))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: GrokProvider.networkUsageEnabledKey)
        let provider = GrokProvider(grokHome: home, client: UnknownFamilyBilling(), userDefaults: defaults)
        let snapshot = try await provider.fetchSnapshot()
        let expected = "Tokei can't tell whether these share one allowance, so they are shown separately."
        let info = snapshot.warnings.filter { $0.message == expected }
        XCTAssertEqual(SharedQuotaPool.disclosure(in: [snapshot]), SharedQuotaPool.unknownGrokFamilyNotice)
        XCTAssertEqual(info.count, 1)
        XCTAssertEqual(info.first?.level, .info)
        XCTAssertEqual(snapshot.quotaWindows.first?.bucketKey, "grok_build_credits")
    }
}

private struct UnknownFamilyBilling: GrokBillingClient {
    func fetchBilling() async throws -> Data {
        Data(#"{"config":{"creditUsagePercent":7}}"#.utf8)
    }
}
