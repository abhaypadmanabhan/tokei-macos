import XCTest
@testable import AIUsageDashboardCore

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

    func testObservedSwitchDecidesTheOfferAndAReadingHidesIt() {
        let empty = snapshot(.grok, windows: [])
        let detail = ProviderDetailQuota(snapshot: empty, snapshots: [empty], now: now)
        XCTAssertEqual(detail.onlineOffer(liveOn: false), .enable)
        XCTAssertEqual(detail.onlineOffer(liveOn: true), .waiting)
        XCTAssertEqual(detail.onlineOffer(liveOn: nil), .enable)

        let live = snapshot(.grok, windows: [pool(.grok, used: 1)])
        let liveDetail = ProviderDetailQuota(snapshot: live, snapshots: [live], now: now)
        for liveOn: Bool? in [false, true, nil] {
            XCTAssertNil(liveDetail.onlineOffer(liveOn: liveOn))
        }
    }

    func testEveryLiveSwitchDecidesTheOfferWhenThereIsNoReading() throws {
        let suite = "ProviderDetailQuotaTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let switched = ProviderID.allCases.filter { ProviderMetadata.liveQuotaEnabledKey(for: $0) != nil }
        XCTAssertEqual(Set(switched), [.codex, .cursor, .antigravity, .grok, .copilot, .opencode])

        for id in switched {
            let key = try XCTUnwrap(ProviderMetadata.liveQuotaEnabledKey(for: id))
            let empty = snapshot(id, windows: [])
            let detail = ProviderDetailQuota(snapshot: empty, snapshots: [empty], now: now)
            defaults.set(true, forKey: key)
            XCTAssertEqual(detail.onlineOffer(for: id, in: defaults), .waiting, "\(id) on: note, no button")
            defaults.set(false, forKey: key)
            XCTAssertEqual(detail.onlineOffer(for: id, in: defaults), .enable, "\(id) off: button")
            defaults.removeObject(forKey: key)
            // Unset reads like the connector: Codex is on by default, every other switch off.
            XCTAssertEqual(detail.onlineOffer(for: id, in: defaults), id == .codex ? .waiting : .enable,
                           "\(id) unset")
        }
    }

    func testOfferIsAbsentWithAReadingAndKeptWithoutALiveSwitch() throws {
        let suite = "ProviderDetailQuotaTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let grok = snapshot(.grok, windows: [pool(.grok, used: 1)])
        defaults.set(false, forKey: GrokProvider.networkUsageEnabledKey)
        XCTAssertNil(ProviderDetailQuota(snapshot: grok, snapshots: [grok], now: now)
            .onlineOffer(for: .grok, in: defaults))

        // Gemini's network flag only gates an injected client; Settings has no switch for it.
        defaults.set(true, forKey: "geminiNetworkUsageEnabled")
        for id in [ProviderID.gemini, .claudeCode] {
            let empty = snapshot(id, windows: [])
            XCTAssertNil(ProviderMetadata.liveUsageEnabled(for: id, in: defaults))
            XCTAssertEqual(ProviderDetailQuota(snapshot: empty, snapshots: [empty], now: now)
                .onlineOffer(for: id, in: defaults), .enable)
        }
    }

    @MainActor
    func testEncryptedSuperDisplayReadingDoesNotChangeAggregateOrTightest() throws {
        let cursor = ProviderSnapshot(
            providerID: .cursor, displayName: "Grok Build", authStatus: .authenticated,
            quotaWindows: [], todayUsage: .unavailable, weekUsage: .unavailable,
            warnings: [ProviderWarning(
                message: "Quota: Grok family pool, shared with Grok; counted once there.", level: .info
            )]
        )
        let grok = snapshot(.grok, windows: [pool(.grok, used: 33)])
        let model = DashboardViewModel(now: { self.now })
        model.snapshots = [cursor, grok]
        let before = model.tightestAccountPressure
        let reading = try XCTUnwrap(model.sharedPoolReading(for: .cursor))
        XCTAssertEqual(reading.usedPercent, 33)
        XCTAssertEqual(reading.providerID, .grok)
        XCTAssertEqual(reading.bucketKey, "supergrok_pool")
        XCTAssertEqual(model.gaugeUtilizations.map(\.providerID), [.grok])
        XCTAssertEqual(model.tightestAccountPressure, before)
        XCTAssertEqual(UtilizationEngine.aggregate(from: model.snapshots)?.coveredProviders, [.grok])
        let detail = ProviderDetailQuota(snapshot: cursor, snapshots: model.snapshots, now: now)
        XCTAssertEqual(detail.windows.first?.used, 33)
        XCTAssertFalse(detail.showsEnableOnline)

        for windows in [[], [pool(.grok, used: 33, resetAt: now)]] {
            model.snapshots = [cursor, snapshot(.grok, windows: windows)]
            XCTAssertNil(model.sharedPoolReading(for: .cursor))
            XCTAssertEqual(QuotaGap.reason(for: cursor),
                           "uses the shared Grok family pool; turn on Grok usage and sign in to Grok")
        }
        model.snapshots = [snapshot(.cursor, windows: []), grok]
        XCTAssertNil(model.sharedPoolReading(for: .cursor), "Non-Super must not borrow the pool")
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
