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

    private func snapshot(_ provider: ProviderID = .codex, time: Date? = nil, used: Double = 36) -> ProviderSnapshot {
        let instant = time ?? now
        return ProviderSnapshot(providerID: provider, displayName: provider.rawValue, authStatus: .authenticated,
            quotaWindows: [QuotaWindow(providerID: provider, type: .weekly, used: used, limit: 100,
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

extension WeeklyMorningCapacityTests {
    func testNoWasteSendsSummaryAloneOncePerCalendarWeek() async throws {
        let center = WeeklyMorningCenter()
        for days in [0, 0, 1, 7] {
            let instant = try XCTUnwrap(calendar.date(byAdding: .day, value: days, to: now))
            let input = [snapshot(time: instant, used: 81)]
            XCTAssertNil(MorningBriefing.make(snapshots: input, now: instant, calendar: calendar))
            await engine(center, time: instant).evaluateMorning(for: input, calendar: calendar,
                samples: [capacityReading(.codex, 81, at: instant),
                          capacityReading(.codex, 74, at: instant.addingTimeInterval(-8 * 86_400))])
        }
        let sent = await center.requests
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.first?.body,
                       "Last 7 days: 81% of your paid plans used; up from 74% the week before.")
        XCTAssertEqual(sent.last?.body, sent.first?.body)
        XCTAssertEqual(sent.first?.sound, false)
        XCTAssertNil(sent.first?.command)
        XCTAssertEqual(sent.first.map { NotificationDestination.destination(for: $0.identifier) }, .overview)
    }

    func testSummaryAndWasteBriefingShareDailyCapInEitherOrder() async {
        for summaryFirst in [true, false] {
            defaults.removePersistentDomain(forName: suite)
            let center = WeeklyMorningCenter()
            for used in summaryFirst ? [81.0, 36.0] : [36.0, 81.0] {
                await engine(center).evaluateMorning(for: [snapshot(used: used)], calendar: calendar,
                                                     samples: [capacityReading(at: now)])
            }
            let sent = await center.requests
            XCTAssertEqual(sent.count, 1)
            XCTAssertTrue(sent.first?.body.contains("Last 7 days:") == true)
            XCTAssertEqual(sent.first?.body.contains("unused"), !summaryFirst)
        }
    }

    func testStandaloneSummaryRespectsHourSwitchesAndReadings() async {
        let center = WeeklyMorningCenter()
        let input = [snapshot(used: 81)]
        let samples = [capacityReading(at: now)]
        defaults.set(10, forKey: MorningBriefing.hourKey)
        await engine(center).evaluateMorning(for: input, samples: samples)
        defaults.set(8, forKey: MorningBriefing.hourKey)
        for key in [NotificationEngine.notificationsEnabledKey, MorningBriefing.enabledKey] {
            defaults.set(false, forKey: key)
            await engine(center).evaluateMorning(for: input, samples: samples)
            defaults.set(true, forKey: key)
        }
        await engine(center).evaluateMorning(for: input)
        await engine(center).evaluateMorning(for: [], samples: samples)
        defaults.set(true, forKey: "provider_hidden_codex")
        await engine(center).evaluateMorning(for: input, samples: samples)
        let suppressed = await center.requests
        XCTAssertTrue(suppressed.isEmpty)
        XCTAssertNil(defaults.object(forKey: "morningCapacitySummaryDeliveredAt"))
        defaults.set(false, forKey: "provider_hidden_codex")
        await engine(center).evaluateMorning(for: input, samples: samples)
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
    }

    func testStandaloneSummaryFailedAndDeniedDeliveryCanRetrySameMorning() async {
        let center = WeeklyMorningCenter()
        for (granted, fails) in [(false, false), (true, true)] {
            await center.configure(granted: granted, fails: fails)
            await engine(center).evaluateMorning(for: [snapshot(used: 81)], samples: [capacityReading(at: now)])
            XCTAssertNil(defaults.object(forKey: "morningCapacitySummaryDeliveredAt"))
        }
        await center.configure(granted: true, fails: false)
        await engine(center).evaluateMorning(for: [snapshot(used: 81)], samples: [capacityReading(at: now)])
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(defaults.object(forKey: "morningCapacitySummaryDeliveredAt") as? Date, now)
    }
}

extension WeeklyMorningCapacityTests {
    private func pickedSnapshot(at time: Date, reset: Date, used: Double = 38,
                                account: String? = nil) -> ProviderSnapshot {
        let window = QuotaWindow(providerID: .codex, type: .weekly, used: used, limit: 100,
            resetAt: reset, confidence: .providerReported, source: "fixture", bucketKey: "weekly",
            observedAt: time, windowDuration: 0)
        let accounts = account.map { [ProviderAccountUsage(id: $0, accountID: $0, label: "Private label",
            quotaWindows: [window], todayUsage: .unavailable, quotaStatus: .eligible)] }
        return ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
            quotaWindows: [window], todayUsage: .unavailable, weekUsage: .unavailable, accounts: accounts)
    }

    private func savePick(at time: Date, reset: Date, used: Double = 38, account: String? = nil) throws {
        let input = [pickedSnapshot(at: time, reset: reset, used: used, account: account)]
        let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: input, now: time))
        briefing.recordDelivery(at: time, snapshots: input, in: defaults)
    }

    private func pickReading(at time: Date, reset: Date, used: Double, account: String? = nil) -> QuotaSample {
        QuotaSample(providerID: .codex, accountID: account, windowType: .weekly, bucketKey: "weekly",
            usedPercent: used, used: used, limit: 100, resetAt: reset, sampledAt: time)
    }

    private func weeklyBody(_ readings: [QuotaSample]) async throws -> String {
        let center = WeeklyMorningCenter()
        await engine(center).evaluateMorning(for: [snapshot(used: 81)], calendar: calendar,
            samples: readings + [capacityReading(at: now)])
        let sent = await center.requests
        return try XCTUnwrap(sent.first?.body)
    }

    func testWeeklyPicksFourOfFiveLeavesUnknownOutOfBothCounts() async throws {
        var readings: [QuotaSample] = []
        for day in (1...6).reversed() {
            let delivered = now.addingTimeInterval(-Double(day) * 86_400)
            let reset = delivered.addingTimeInterval(3600)
            try savePick(at: delivered, reset: reset)
            if day != 6 {
                readings.append(pickReading(at: delivered.addingTimeInterval(60), reset: reset,
                                            used: day == 5 ? 42 : 43))
            }
        }
        let body = try await weeklyBody(readings)
        XCTAssertTrue(body.hasSuffix("You used 4 of last week's 5 morning picks."), body)
    }

    func testWeeklyPicksOnlyTwoKnownSayNothing() async throws {
        var readings: [QuotaSample] = []
        for day in (1...3).reversed() {
            let delivered = now.addingTimeInterval(-Double(day) * 86_400)
            let reset = delivered.addingTimeInterval(3600)
            try savePick(at: delivered, reset: reset)
            if day != 3 { readings.append(pickReading(at: delivered.addingTimeInterval(60), reset: reset, used: 80)) }
        }
        let body = try await weeklyBody(readings)
        XCTAssertFalse(body.contains("morning picks"), body)
    }

    func testWeeklyPicksRepeatedCycleDoesNotCreditOneBusyDayTwice() async throws {
        let reset = now.addingTimeInterval(3600)
        for day in [3, 2, 1] {
            try savePick(at: now.addingTimeInterval(-Double(day) * 86_400), reset: reset)
        }
        let readings = [3, 2, 1].map { day in
            pickReading(at: now.addingTimeInterval(-Double(day) * 86_400 + 60), reset: reset,
                        used: day == 1 ? 50 : 38)
        }
        let body = try await weeklyBody(readings)
        XCTAssertTrue(body.hasSuffix("You used 1 of last week's 3 morning picks."), body)
    }

    func testWeeklyPicksNewCycleAndOtherAccountAreUnknown() async throws {
        var readings: [QuotaSample] = []
        for day in (1...4).reversed() {
            let delivered = now.addingTimeInterval(-Double(day) * 86_400)
            let reset = delivered.addingTimeInterval(3600)
            try savePick(at: delivered, reset: reset, account: "first")
            readings.append(pickReading(at: delivered.addingTimeInterval(60),
                reset: day == 3 ? reset.addingTimeInterval(86_400) : reset,
                used: 80, account: day == 4 ? "second" : "first"))
        }
        let body = try await weeklyBody(readings)
        XCTAssertFalse(body.contains("morning picks"), body)
    }

    func testCorruptPickHistoryAndSinglePickUpgradeDoNotInventKnownPicks() async throws {
        defaults.set(Data("broken".utf8), forKey: "morningPickHistory")
        let delivered = now.addingTimeInterval(-86_400)
        try savePick(at: delivered, reset: now.addingTimeInterval(3600))
        defaults.removeObject(forKey: "morningPickHistory") // Old install has only the single saved pick.
        let body = try await weeklyBody([])
        XCTAssertFalse(body.contains("morning picks"), body)
    }

    func testWeeklyPicksExcludedPlanSaysNothing() async throws {
        var readings: [QuotaSample] = []
        for day in (1...3).reversed() {
            let delivered = now.addingTimeInterval(-Double(day) * 86_400)
            let reset = delivered.addingTimeInterval(3600)
            try savePick(at: delivered, reset: reset)
            readings.append(pickReading(at: delivered.addingTimeInterval(60), reset: reset, used: 80))
        }
        RoutingPreferences.save([.codex], in: defaults)
        let body = try await weeklyBody(readings)
        XCTAssertFalse(body.contains("morning picks"), body)
    }
}

extension WeeklyMorningCapacityTests {
    private func scheduleCalendar(_ locale: String = "en_US") -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.locale = Locale(identifier: locale)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        value.firstWeekday = 1
        return value
    }

    private func scheduleDate(_ day: Int, calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 8))!
    }

    func testWeekdaysSkipsSaturdayWithoutRecordingThenDeliversMonday() async {
        defaults.set("weekdays", forKey: "morningBriefingDays")
        let calendar = scheduleCalendar()
        let saturday = scheduleDate(19, calendar: calendar)
        let center = WeeklyMorningCenter()
        defaults.set(true, forKey: MorningBriefing.enabledKey)
        let before = defaults.dictionaryRepresentation()
        await engine(center, time: saturday).evaluateMorning(for: [snapshot(time: saturday)], calendar: calendar,
                                                            samples: [capacityReading(at: saturday)])
        let skipped = await center.requests
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertEqual(defaults.dictionaryRepresentation() as NSDictionary, before as NSDictionary)
        let monday = scheduleDate(21, calendar: calendar)
        await engine(center, time: monday).evaluateMorning(for: [snapshot(time: monday)], calendar: calendar,
                                                          samples: [capacityReading(at: monday)])
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent.first?.body.contains("unused") == true)
        XCTAssertTrue(sent.first?.body.contains("Last 7 days:") == true)
    }

    func testEveryDayAndMissingSettingDeliverSaturday() async {
        let calendar = scheduleCalendar()
        let saturday = scheduleDate(19, calendar: calendar)
        for setting in [nil, "everyDay"] as [String?] {
            defaults.removePersistentDomain(forName: suite)
            if let setting { defaults.set(setting, forKey: "morningBriefingDays") }
            let center = WeeklyMorningCenter()
            await engine(center, time: saturday).evaluateMorning(for: [snapshot(time: saturday)], calendar: calendar)
            let sent = await center.requests
            XCTAssertEqual(sent.count, 1)
        }
    }

    func testRegionalWeekendAndSummaryWaitForFirstAllowedDay() async {
        defaults.set("weekdays", forKey: "morningBriefingDays")
        let calendar = scheduleCalendar("he_IL")
        let center = WeeklyMorningCenter()
        // Israel's Friday and Saturday weekend differs from the US calendar.
        for day in [18, 19] {
            let instant = scheduleDate(day, calendar: calendar)
            XCTAssertTrue(calendar.isDateInWeekend(instant))
            await engine(center, time: instant).evaluateMorning(for: [snapshot(time: instant, used: 81)],
                calendar: calendar, samples: [capacityReading(at: instant)])
        }
        let skipped = await center.requests
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertNil(defaults.object(forKey: "morningCapacitySummaryDeliveredAt"))
        for day in [20, 21] {
            let instant = scheduleDate(day, calendar: calendar)
            XCTAssertFalse(calendar.isDateInWeekend(instant))
            await engine(center, time: instant).evaluateMorning(for: [snapshot(time: instant, used: 81)],
                calendar: calendar, samples: [capacityReading(at: instant)])
        }
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent.first?.body.hasPrefix("Last 7 days:") == true)
        XCTAssertEqual(defaults.object(forKey: "morningCapacitySummaryDeliveredAt") as? Date,
                       scheduleDate(20, calendar: calendar))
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
