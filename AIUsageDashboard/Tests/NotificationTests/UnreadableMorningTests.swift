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
        // Isolate loss-of-readings warnings from the separately tested weekly summary.
        defaults.set(now, forKey: "morningCapacitySummaryDeliveredAt")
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

extension UnreadableMorningTests {
    private func claude(readAt: Date?, resetAt: Date? = nil) -> ProviderSnapshot {
        ProviderSnapshot(providerID: .claudeCode, displayName: "Claude Code", authStatus: .unknown,
            quotaWindows: readAt.map { [QuotaWindow(providerID: .claudeCode, type: .weekly, used: 95, limit: 100,
                resetAt: resetAt ?? now.addingTimeInterval(7 * 86_400), confidence: .providerReported,
                source: "Claude Code status line", observedAt: $0)] } ?? [],
            todayUsage: .unavailable, weekUsage: .unavailable)
    }

    func testIdleClaudeAcrossThreeMorningsDoesNotWarnButLostReadingWarnsOnce() async {
        let center = UnreadableCenter()
        defaults.set([Int](), forKey: "notificationThresholds.claude_code")
        let samples = [QuotaSample(providerID: .claudeCode, windowType: .weekly, bucketKey: "seven_day",
            usedPercent: 95, used: 95, limit: 100, sampledAt: now.addingTimeInterval(-10 * 3600))]
        for day in 0..<3 {
            let morning = now.addingTimeInterval(Double(day) * 86_400)
            let idle = claude(readAt: morning.addingTimeInterval(-10 * 3600))
            XCTAssertTrue(RoutePlan.make(snapshots: [idle], now: morning).rows.isEmpty)
            await engine(center, at: morning).evaluateThresholds(for: [idle], samples: samples)
            let evening = morning.addingTimeInterval(14 * 3600)
            await engine(center, at: evening).evaluateThresholds(for: [claude(readAt: evening)], samples: samples)
        }
        let idleCount = await count(center)
        XCTAssertEqual(idleCount, 0, "An idle status-line plan must not warn every morning")
        for day in 3..<6 {
            await engine(center, at: now.addingTimeInterval(Double(day) * 86_400))
                .evaluateThresholds(for: [claude(readAt: nil)], samples: samples)
        }
        let lostCount = await count(center)
        XCTAssertEqual(lostCount, 1, "Missing readings still warn once until recovery")
    }

    func testExpiredClaudeStatusLineReadingStillWarns() async {
        let center = UnreadableCenter()
        defaults.set([Int](), forKey: "notificationThresholds.claude_code")
        await engine(center).evaluateThresholds(for: [claude(readAt: now.addingTimeInterval(-10 * 3600),
                                                          resetAt: now)])
        let sent = await count(center)
        XCTAssertEqual(sent, 1)
    }
}

extension UnreadableMorningTests {
    func testOfflineRefreshStaysSilentWithoutConsumingWarning() async {
        let center = UnreadableCenter()
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history(), refreshWasOnline: false)
        let sent = await count(center)
        XCTAssertEqual(sent, 0, "An offline wake must not suggest fixing sign-ins")
        XCTAssertFalse(defaults.bool(forKey: "morningUnreadableDelivered"))
    }

    func testOfflineThenOnlineWithReadingsStaysSilent() async {
        let center = UnreadableCenter()
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history(), refreshWasOnline: false)
        await engine(center).evaluateThresholds(for: [snapshot(readAt: now)], samples: history(),
                                                refreshWasOnline: true)
        let sent = await count(center)
        XCTAssertEqual(sent, 0)
    }

    func testOfflineThenOnlineStillUnreadableWarnsOnceAcrossRelaunch() async {
        let center = UnreadableCenter()
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history(), refreshWasOnline: false)
        let offline = await count(center)
        XCTAssertEqual(offline, 0)
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history(), refreshWasOnline: true)
        await engine(center).evaluateThresholds(for: [snapshot()], samples: history(), refreshWasOnline: true)
        let online = await count(center)
        XCTAssertEqual(online, 1)
    }

    func testOfflineDoesNotChangeNormalBriefing() async {
        let center = UnreadableCenter()
        await engine(center).evaluateThresholds(for: [snapshot(readAt: now, used: 20)], samples: history(),
                                                refreshWasOnline: false)
        let requests = await center.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(requests.first?.body.contains("unused") == true)
        XCTAssertFalse(defaults.bool(forKey: "morningUnreadableDelivered"))
    }

    func testFailedSignInOnlineStillWarns() async {
        let center = UnreadableCenter()
        let signedOut = ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .unauthenticated,
                                        todayUsage: .unavailable, weekUsage: .unavailable)
        await engine(center).evaluateThresholds(for: [signedOut], samples: history(), refreshWasOnline: true)
        let requests = await center.requests
        XCTAssertEqual(requests.map(\.body), [UnreadableMorning.body])
    }
}

extension UnreadableMorningTests {
    func testWeekdaysSkipsUnreadableSaturdayWithoutRecordingThenWarnsMonday() async {
        defaults.set("weekdays", forKey: "morningBriefingDays")
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let center = UnreadableCenter()
        defaults.set(true, forKey: MorningBriefing.enabledKey)
        let before = defaults.dictionaryRepresentation()
        for day in [19, 21] {
            let instant = calendar.date(from: DateComponents(year: 2026, month: 12, day: day,
                                                             hour: 8, minute: 30))!
            await engine(center, at: instant).evaluateMorning(for: [snapshot()], calendar: calendar,
                                                             samples: history(), refreshCompleted: true)
            let sent = await center.requests
            if day == 19 {
                XCTAssertTrue(sent.isEmpty)
                XCTAssertEqual(defaults.dictionaryRepresentation() as NSDictionary, before as NSDictionary)
            } else {
                XCTAssertEqual(sent.map(\.body), [UnreadableMorning.body])
            }
        }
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
