import XCTest
import AIUsageDashboardCore

final class ProviderDetailQuotaTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_796_160_000)

    func testGrokLiveWindowSuppliesConfidenceWithoutLocalTokensOrAnEnableButton() {
        let grok = snapshot(.grok, windows: [pool(.grok, used: 1)])
        let detail = ProviderDetailQuota(snapshot: grok, snapshots: [grok], now: now)
        XCTAssertEqual(detail.readingConfidence, .providerReported)
        XCTAssertFalse(detail.showsEnableOnline)
        XCTAssertEqual(detail.windows.first?.used, 1)
    }

    func testExpiredWindowDoesNotClaimAReading() {
        let grok = snapshot(.grok, windows: [pool(.grok, used: 1, resetAt: now)])
        let detail = ProviderDetailQuota(snapshot: grok, snapshots: [grok], now: now)
        XCTAssertEqual(detail.readingConfidence, .unavailable)
        XCTAssertTrue(detail.showsEnableOnline)
    }

    func testBothDetailsUseTheCanonicalGrokReadingWithoutDoubleCounting() throws {
        let snapshots = SharedQuotaPool.deduplicated([
            snapshot(.grok, windows: [pool(.grok, used: 1)]),
            snapshot(.cursor, windows: [pool(.cursor, used: 9)])
        ], now: now)
        XCTAssertEqual(snapshots.flatMap(\.quotaWindows).count, 1)
        for id in [ProviderID.grok, .cursor] {
            let snapshot = try XCTUnwrap(snapshots.first { $0.providerID == id })
            let detail = ProviderDetailQuota(snapshot: snapshot, snapshots: snapshots, now: now)
            XCTAssertEqual(detail.readingConfidence, .providerReported)
            XCTAssertEqual(detail.windows.map(\.providerID), [.grok])
            XCTAssertEqual(detail.windows.compactMap(\.used), [1])
            XCTAssertFalse(detail.showsEnableOnline)
        }
    }

    func testGrokDetailUsesCursorReadingAndCursorWithoutThePoolStaysSeparate() {
        let grok = snapshot(.grok, windows: [])
        let cursor = snapshot(.cursor, windows: [pool(.cursor, used: 9)])
        let grokDetail = ProviderDetailQuota(snapshot: grok, snapshots: [grok, cursor], now: now)
        XCTAssertEqual(grokDetail.windows.map(\.providerID), [.cursor])
        XCTAssertEqual(grokDetail.readingConfidence, .providerReported)
        XCTAssertFalse(grokDetail.showsEnableOnline)

        let emptyCursor = snapshot(.cursor, windows: [])
        let liveGrok = snapshot(.grok, windows: [pool(.grok, used: 1)])
        let cursorDetail = ProviderDetailQuota(snapshot: emptyCursor, snapshots: [liveGrok, emptyCursor], now: now)
        XCTAssertTrue(cursorDetail.windows.isEmpty)
        XCTAssertEqual(cursorDetail.readingConfidence, .unavailable)
    }

    private func snapshot(_ provider: ProviderID, windows: [QuotaWindow]) -> ProviderSnapshot {
        ProviderSnapshot(providerID: provider, displayName: provider.rawValue, authStatus: .authenticated,
                         quotaWindows: windows, todayUsage: .unavailable, weekUsage: .unavailable)
    }

    private func pool(_ provider: ProviderID, used: Double, resetAt: Date? = nil) -> QuotaWindow {
        QuotaWindow(providerID: provider, type: .weekly, used: used, limit: 100,
                    resetAt: resetAt ?? now.addingTimeInterval(86_400), confidence: .providerReported,
                    source: "fixture", label: SharedQuotaPool.superGrokLabel,
                    bucketKey: SharedQuotaPool.superGrokBucketKey, observedAt: now)
    }
}
