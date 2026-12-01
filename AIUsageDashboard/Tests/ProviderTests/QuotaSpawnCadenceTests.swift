import XCTest
@testable import AIUsageDashboardCore

final class QuotaSpawnCadenceTests: XCTestCase {
    func testAntigravityLiveReadingWithoutResetTimeCanStayLiveBetweenAttempts() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func window(_ reset: Date?) -> QuotaWindow {
            QuotaWindow(providerID: .antigravity, type: .weekly, used: 10, limit: 100,
                        remaining: 90, resetAt: reset, confidence: .providerReported, source: "fixture")
        }
        XCTAssertTrue(AntigravityQuotaClientImpl.liveWindowsAreCurrent([window(nil)], at: now),
                      "an absent reset time must not downgrade a still-live reading")
        XCTAssertTrue(AntigravityQuotaClientImpl.liveWindowsAreCurrent([window(now.addingTimeInterval(1))], at: now))
        XCTAssertFalse(AntigravityQuotaClientImpl.liveWindowsAreCurrent([window(now)], at: now))
    }

    func testAntigravityFailedDiscoveryRunsAtMostEveryFiveMinutes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = CadenceClock()
        let discoverer = CountingQuotaDiscovery()
        let client = AntigravityQuotaClientImpl(discoverer: discoverer, now: { clock.now() }, cacheDirectory: root)
        _ = try? await client.fetchQuotaWindows()
        clock.advance(by: 15)
        _ = try? await client.fetchQuotaWindows()
        clock.advance(by: 284)
        _ = try? await client.fetchQuotaWindows()
        let early = await discoverer.calls
        XCTAssertEqual(early, 1, "file refreshes must not repeatedly spawn ps and lsof")
        clock.advance(by: 1)
        _ = try? await client.fetchQuotaWindows()
        let due = await discoverer.calls
        XCTAssertEqual(due, 2)
    }
}

private actor CountingQuotaDiscovery: AntigravityQuotaEndpointDiscovering {
    var calls = 0
    func discoverEndpoint() async -> AntigravityQuotaEndpoint? {
        calls += 1
        return nil
    }
}

private final class CadenceClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_800_000_000)
    func now() -> Date { lock.withLock { date } }
    func advance(by seconds: TimeInterval) { lock.withLock { date.addTimeInterval(seconds) } }
}
