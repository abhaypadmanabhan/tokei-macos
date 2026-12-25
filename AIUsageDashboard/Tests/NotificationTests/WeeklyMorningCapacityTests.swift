import Foundation
import XCTest
import UserNotifications
@testable import AIUsageDashboardCore

final class WeeklyMorningCapacityTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "weekly-morning-" + UUID().uuidString
    private var calendar: Calendar { .current }
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 8))! }

    override func setUpWithError() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private func snapshot(_ provider: ProviderID = .codex, time: Date? = nil) -> ProviderSnapshot {
        let instant = time ?? now
        return ProviderSnapshot(providerID: provider, displayName: provider.rawValue, authStatus: .authenticated,
            quotaWindows: [QuotaWindow(providerID: provider, type: .weekly, used: 36, limit: 100,
                resetAt: instant.addingTimeInterval(86_400), confidence: .providerReported,
                source: "fixture", observedAt: instant)], todayUsage: .unavailable, weekUsage: .unavailable)
    }

    private func engine(_ center: WeeklyMorningCenter, time: Date? = nil) -> NotificationEngine {
        NotificationEngine(notificationCenter: center, clock: WeeklyMorningClock(time: time ?? now),
                           userDefaults: defaults)
    }

    private func capacityReading(_ provider: ProviderID = .codex, _ percent: Double = 62,
                                 at instant: Date) -> QuotaSample {
        QuotaSample(providerID: provider, windowType: .weekly, bucketKey: "\(provider.rawValue)_weekly",
                    usedPercent: percent, used: percent, limit: 100,
                    resetAt: instant.addingTimeInterval(100), sampledAt: instant.addingTimeInterval(-100))
    }

    func testWeeklyCapacityFirstDeliveryPersistsAndResetsOnCalendarWeek() async throws {
        var monday = Calendar(identifier: .gregorian)
        monday.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        monday.firstWeekday = 2
        let sunday = try XCTUnwrap(monday.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 8)))
        let center = WeeklyMorningCenter()
        // Friday/Saturday share a week; Sunday/Monday prove the user's Monday week boundary.
        for offset in [-2, -1, 0, 1] {
            let instant = try XCTUnwrap(monday.date(byAdding: .day, value: offset, to: sunday))
            await engine(center, time: instant).evaluateMorning(for: [snapshot(time: instant)], calendar: monday,
                samples: [capacityReading(at: instant),
                          capacityReading(.codex, 54, at: instant.addingTimeInterval(-8 * 86_400))])
        }
        let sent = await center.requests
        XCTAssertEqual(sent.count, 4)
        XCTAssertTrue(sent[0].body.hasSuffix("Last 7 days: 62% of your paid plans used; up from 54% the week before."))
        XCTAssertFalse(sent[1].body.contains("Last 7 days:"))
        XCTAssertFalse(sent[2].body.contains("Last 7 days:"))
        XCTAssertTrue(sent[3].body.contains("Last 7 days:"))
    }

    func testWeeklyCapacityFailedAndDeniedDeliveryKeepSummaryForRetry() async {
        let center = WeeklyMorningCenter()
        let samples = [capacityReading(at: now)]
        await center.configure(granted: false, fails: false)
        await engine(center).evaluateMorning(for: [snapshot()], samples: samples)
        await center.configure(granted: true, fails: true)
        await engine(center).evaluateMorning(for: [snapshot()], samples: samples)
        await center.configure(granted: true, fails: false)
        await engine(center).evaluateMorning(for: [snapshot()], samples: samples)
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent.first?.body.hasSuffix("Last 7 days: 62% of your paid plans used.") == true)
    }

    func testWeeklyCapacityNoReadingsDoNotConsumeWeekOrCauseNotification() async throws {
        let center = WeeklyMorningCenter()
        await engine(center).evaluateMorning(for: [], samples: [capacityReading(at: now)])
        var sent = await center.requests
        XCTAssertTrue(sent.isEmpty)
        await engine(center).evaluateMorning(for: [snapshot()])
        sent = await center.requests
        XCTAssertEqual(sent.count, 1)
        XCTAssertFalse(sent[0].body.contains("Last 7 days:"))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: now))
        await engine(center, time: tomorrow).evaluateMorning(for: [snapshot(time: tomorrow)],
            samples: [capacityReading(at: tomorrow)])
        sent = await center.requests
        XCTAssertEqual(sent.count, 2)
        XCTAssertTrue(sent[1].body.hasSuffix("Last 7 days: 62% of your paid plans used."))
    }

    func testWeeklyCapacityExcludesHiddenPlansLikeOverview() async {
        defaults.set(true, forKey: "provider_hidden_claude_code")
        let center = WeeklyMorningCenter()
        await engine(center).evaluateMorning(for: [snapshot(), snapshot(.claudeCode)],
            samples: [capacityReading(at: now), capacityReading(.claudeCode, 98, at: now)])
        let sent = await center.requests
        XCTAssertTrue(sent.first?.body.hasSuffix("Last 7 days: 62% of your paid plans used.") == true)
    }

    func testWeeklyCapacityPartialCoverageUsesOverviewComparison() async {
        let center = WeeklyMorningCenter()
        let samples = [capacityReading(at: now), capacityReading(.claudeCode, 98, at: now),
                       capacityReading(.codex, 54, at: now.addingTimeInterval(-8 * 86_400))]
        await engine(center).evaluateMorning(for: [snapshot(), snapshot(.claudeCode)], samples: samples)
        let sent = await center.requests
        XCTAssertTrue(sent.first?.body.hasSuffix("Last 7 days: 80% of your paid plans used; " +
            "on the plans measured both weeks: 62%, up from 54%.") == true)
    }
}

private struct WeeklyMorningClock: Clock {
    let time: Date
    func now() -> Date { time }
}

private actor WeeklyMorningCenter: UserNotificationCenter {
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
