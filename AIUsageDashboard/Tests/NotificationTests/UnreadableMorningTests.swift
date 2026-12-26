import Foundation
import XCTest
import UserNotifications
@testable import AIUsageDashboardCore

final class UnreadableMorningTests: XCTestCase {
    private let suite = "unreadable-morning-" + UUID().uuidString
    private var defaults: UserDefaults!
    private var now: Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 8, minute: 30))!
    }
    override func setUpWithError() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set([Int](), forKey: "notificationThresholds.codex")
        defaults.set(false, forKey: "predictiveQuotaWarningsEnabled")
    }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func engine(_ center: UnreadableCenter, at time: Date? = nil) -> NotificationEngine {
        NotificationEngine(notificationCenter: center, clock: UnreadableClock(time: time ?? now),
                           userDefaults: defaults)
    }
    private func snapshot(readAt: Date? = nil, used: Double = 95) -> ProviderSnapshot {
        ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
            quotaWindows: readAt.map { [QuotaWindow(providerID: .codex, type: .weekly, used: used, limit: 100,
                resetAt: now.addingTimeInterval(86_400), confidence: .providerReported, source: "fixture",
                observedAt: $0)] } ?? [], todayUsage: .unavailable, weekUsage: .unavailable)
    }
    private func history(age: TimeInterval = 86_400) -> [QuotaSample] {
        [QuotaSample(providerID: .codex, windowType: .weekly, bucketKey: "codex_weekly", usedPercent: 40,
                     used: 40, limit: 100, sampledAt: now.addingTimeInterval(-age))]
    }
    private func count(_ center: UnreadableCenter) async -> Int { await center.requests.count }

    func testGracePeriodAndCompletedRefreshAreRequired() async {
        let center = UnreadableCenter()
        await engine(center).evaluateMorning(for: [snapshot()], samples: history())
        let startup = await count(center)
        XCTAssertEqual(startup, 0)
        await engine(center, at: now.addingTimeInterval(-1)).evaluateThresholds(for: [snapshot()], samples: history())
        let early = await count(center)
        XCTAssertEqual(early, 0)
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history())
        let requests = await center.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.body,
            "Tokei can't read your plans this morning. Open Tokei to see which one needs attention.")
        XCTAssertEqual(requests.first.map { NotificationDestination.destination(for: $0.identifier) }, .some(.overview))
    }

    func testPersistsUntilRecoveryAndLeavesNormalBriefingAvailable() async {
        let center = UnreadableCenter()
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history())
        await engine(center, at: now.addingTimeInterval(86_400))
            .evaluateThresholds(for: [snapshot()], samples: history())
        let repeated = await count(center)
        XCTAssertEqual(repeated, 1)
        // A full but fresh plan is readable even though it has nothing to waste.
        await engine(center).evaluateThresholds(for: [snapshot(readAt: now)], samples: history())
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history())
        let rearmed = await count(center)
        XCTAssertEqual(rearmed, 2)
        await engine(center).evaluateMorning(for: [snapshot(readAt: now, used: 20)])
        let requests = await center.requests
        XCTAssertEqual(requests.count, 3)
        XCTAssertTrue(requests.last?.body.contains("unused") == true)
    }

    func testNewUsersOldHistoryAndFreshFullPlansStaySilent() async {
        let center = UnreadableCenter()
        await engine(center).evaluateThresholds(for: [snapshot()])
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history(age: 14 * 86_400 + 1))
        await engine(center).evaluateThresholds(for: [snapshot(readAt: now)], samples: history())
        let sent = await count(center)
        XCTAssertEqual(sent, 0)
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history(age: 14 * 86_400))
        let boundary = await count(center)
        XCTAssertEqual(boundary, 1)
    }

    func testDisabledSwitchesAndRoutingOptOutStaySilent() async {
        for key in [NotificationEngine.notificationsEnabledKey, MorningBriefing.enabledKey,
                    CodexProvider.liveQuotaEnabledKey] {
            defaults.set(false, forKey: key)
            let center = UnreadableCenter()
            await engine(center).evaluateThresholds(for: [snapshot()], samples: history())
            let sent = await count(center)
            XCTAssertEqual(sent, 0, key)
            defaults.set(true, forKey: key)
        }
        RoutingPreferences.save([.codex], in: defaults)
        let center = UnreadableCenter()
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history())
        let excluded = await count(center)
        XCTAssertEqual(excluded, 0)
        RoutingPreferences.save([], in: defaults)
        defaults.set(9, forKey: MorningBriefing.hourKey)
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history())
        let beforeHour = await count(center)
        XCTAssertEqual(beforeHour, 0)
        await engine(center, at: now.addingTimeInterval(3600)).evaluateThresholds(for: [snapshot()], samples: history())
        let atHour = await count(center)
        XCTAssertEqual(atHour, 1)
    }

    func testFailedOrDeniedDeliveryDoesNotConsumeWarning() async {
        let center = UnreadableCenter()
        await center.configure(granted: false, fails: false)
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history())
        await center.configure(granted: true, fails: true)
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history())
        await center.configure(granted: true, fails: false)
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history())
        let sent = await count(center)
        XCTAssertEqual(sent, 1)
    }
}

private struct UnreadableClock: Clock {
    let time: Date
    func now() -> Date { time }
}
private actor UnreadableCenter: UserNotificationCenter {
    private(set) var requests: [NotificationRequest] = []
    private var granted = true
    private var fails = false
    func configure(granted: Bool, fails: Bool) { self.granted = granted; self.fails = fails }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { granted }
    func add(request: NotificationRequest) async throws {
        if fails { throw CocoaError(.fileWriteUnknown) }
        requests.append(request)
    }
}
