import AppKit
import XCTest
import UserNotifications
@testable import AIUsageDashboardCore

final class MorningBriefingTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    private var calendar: Calendar { .current }
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 8))! }

    override func setUpWithError() throws {
        suite = "morning-test-" + UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: "predictiveQuotaWarningsEnabled")
        for provider in ProviderID.allCases {
            defaults.set([Int](), forKey: "notificationThresholds.\(provider.rawValue)")
        }
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
    }

    private func snapshot(_ provider: ProviderID = .codex, used: Double = 36,
                          type: QuotaWindowType = .weekly, resetIn: TimeInterval = 86_400,
                          age: TimeInterval? = 0, confidence: MetricConfidence = .providerReported,
                          time: Date? = nil) -> ProviderSnapshot {
        let instant = time ?? now
        let window = QuotaWindow(providerID: provider, type: type, used: used, limit: 100,
                                 resetAt: instant.addingTimeInterval(resetIn), confidence: confidence,
                                 source: "fixture", observedAt: age.map { instant.addingTimeInterval(-$0) })
        return ProviderSnapshot(providerID: provider, displayName: provider == .codex ? "Codex" : "Claude Code",
                                authStatus: .authenticated, quotaWindows: [window],
                                todayUsage: .unavailable, weekUsage: .unavailable)
    }

    private func engine(_ center: MorningCenter, time: Date? = nil) -> NotificationEngine {
        NotificationEngine(notificationCenter: center, clock: MorningClock(time: time ?? now), userDefaults: defaults)
    }

    func testStoredRoutingExclusionRemovesProviderFromMorningNotification() async {
        defaults.set(["codex"], forKey: "routingExcludedProviderIDs")
        let center = MorningCenter()
        await engine(center).evaluateThresholds(for: [snapshot(), snapshot(.claudeCode, used: 50)])
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
        XCTAssertFalse(sent.first?.body.contains("Codex") == true)
        XCTAssertTrue(sent.first?.body.contains("Claude Code") == true)
        XCTAssertEqual(sent.first?.command, "claude")
        defaults.set(["codex", "claude_code"], forKey: "routingExcludedProviderIDs")
        let emptyCenter = MorningCenter()
        await engine(emptyCenter).evaluateThresholds(for: [snapshot(), snapshot(.claudeCode, used: 50)])
        let empty = await emptyCenter.requests
        XCTAssertTrue(empty.isEmpty)
    }

    func testMixedSnapshotChoosesLargestUnusedWindowAndNamesRoute() async {
        let center = MorningCenter()
        await engine(center).evaluateThresholds(for: [snapshot(.claudeCode, used: 50), snapshot()])
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent.first?.body.hasPrefix("Codex weekly: 64% unused, resets ") == true)
        XCTAssertTrue(sent.first?.body.contains("Route today's work to Codex.") == true)
        XCTAssertEqual(sent.first?.sound, false)
    }

    func testWeeklyCostUsesProratedShareAndRoundsToWholeDollars() async {
        MaxxerPlanCostStore(defaults: defaults).setMonthlyUSD(100, for: "codex")
        let center = MorningCenter()
        await engine(center).evaluateThresholds(for: [snapshot(used: 38)])
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
        let prefix = "Codex weekly: 62% unused (about $14 of $23 this week), resets "
        XCTAssertTrue(sent.first?.body.hasPrefix(prefix) == true)
    }

    func testTwentyDollarMonthlyPlanShowsThreeOfFiveDollarsThisWeek() async {
        MaxxerPlanCostStore(defaults: defaults).setMonthlyUSD(20, for: "codex")
        let center = MorningCenter()
        await engine(center).evaluateThresholds(for: [snapshot()])
        let sent = await center.requests
        let prefix = "Codex weekly: 64% unused (about $3 of $5 this week), resets "
        XCTAssertTrue(sent.first?.body.hasPrefix(prefix) == true)
    }

    func testCostForAnotherProviderDoesNotChangeText() async {
        let input = [snapshot()]
        let expected = MorningBriefing.make(snapshots: input, now: now, calendar: calendar)?.body
        MaxxerPlanCostStore(defaults: defaults).setMonthlyUSD(100, for: "claude_code")
        let center = MorningCenter()
        await engine(center).evaluateThresholds(for: input)
        let sent = await center.requests
        XCTAssertEqual(sent.first?.body, expected)
    }

    func testFiveHourCostLeavesTextUnchanged() async {
        await assertCostLeavesTextUnchanged(type: .fiveHour, cost: 100)
    }

    func testSubDollarWeeklyShareLeavesTextUnchanged() async {
        await assertCostLeavesTextUnchanged(type: .weekly, cost: 1)
    }

    func testSubDollarUnusedValueLeavesTextUnchanged() async {
        await assertCostLeavesTextUnchanged(type: .weekly, cost: 3)
    }

    private func assertCostLeavesTextUnchanged(type: QuotaWindowType, cost: Double) async {
        let input = [snapshot(type: type)]
        let expected = MorningBriefing.make(snapshots: input, now: now, calendar: calendar)?.body
        MaxxerPlanCostStore(defaults: defaults).setMonthlyUSD(cost, for: "codex")
        let center = MorningCenter()
        await engine(center).evaluateThresholds(for: input)
        let sent = await center.requests
        XCTAssertEqual(sent.first?.body, expected)
    }

    func testInvalidWindowsNeverAuthorizeOrNotify() async {
        let invalid = [
            snapshot(type: .credits), snapshot(type: .perModel), snapshot(type: .lifetime),
            snapshot(age: 1800), snapshot(age: 1801), snapshot(age: nil), snapshot(age: -1),
            snapshot(confidence: .estimated), snapshot(confidence: .unavailable),
            snapshot(used: 60.001), snapshot(resetIn: 7 * 86_400 + 1), snapshot(resetIn: 0)
        ]
        let center = MorningCenter()
        for input in invalid { await engine(center).evaluateThresholds(for: [input]) }
        let sent = await center.requests
        let asked = await center.authorizationCount
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(asked, 0)
    }

    func testUnknownLengthFortyPercentAtSevenDayBoundaryQualifies() async {
        let center = MorningCenter()
        await engine(center).evaluateThresholds(for: [snapshot(used: 60, type: .monthly,
                                                                  resetIn: 7 * 86_400, confidence: .exact)])
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent.first?.body.contains("40% unused") == true)
    }

    func testBeforeEightSilentThenAtEightFires() async {
        let center = MorningCenter()
        let early = now.addingTimeInterval(-1)
        await engine(center, time: early).evaluateThresholds(for: [snapshot(time: early)])
        let before = await center.requests
        XCTAssertTrue(before.isEmpty)
        await engine(center).evaluateThresholds(for: [snapshot()])
        let after = await center.requests
        XCTAssertEqual(after.count, 1)
    }

    func testSelectedHourSuppressesAt959AndFiresAt1000() async {
        defaults.set(10, forKey: "morningBriefingHour")
        let center = MorningCenter()
        let early = calendar.date(bySettingHour: 9, minute: 59, second: 0, of: now)!
        let ten = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: now)!
        await engine(center, time: early).evaluateThresholds(for: [snapshot(time: early)])
        let before = await center.requests
        XCTAssertTrue(before.isEmpty)
        await engine(center, time: ten).evaluateThresholds(for: [snapshot(time: ten)])
        let after = await center.requests
        XCTAssertEqual(after.count, 1)
        XCTAssertTrue(after.first?.identifier.hasPrefix("morning_") == true)
    }

    func testBriefingOffWithBurnOnSendsOnlyBurn() async {
        defaults.set(false, forKey: "morningBriefingEnabled")
        defaults.set(true, forKey: BurnNudgePolicy.enabledKey)
        let center = MorningCenter()
        let subject = engine(center)
        await subject.evaluateThresholds(for: [snapshot(resetIn: 5 * 3600)])
        await subject.evaluateBurn(burnSnapshot(time: now, resetIn: 5 * 3600), calendar: calendar)
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent.first?.identifier.hasPrefix("burn_") == true)
    }

    func testBurnOffMigratesBriefingOffOnceAndCanBeOverridden() async {
        defaults.set(false, forKey: BurnNudgePolicy.enabledKey)
        let center = MorningCenter()
        await engine(center).evaluateThresholds(for: [snapshot()])
        XCTAssertEqual(defaults.object(forKey: "morningBriefingEnabled") as? Bool, false)
        defaults.set(true, forKey: BurnNudgePolicy.enabledKey)
        await engine(center).evaluateThresholds(for: [snapshot()])
        let migrated = await center.requests
        XCTAssertTrue(migrated.isEmpty)
        defaults.set(false, forKey: BurnNudgePolicy.enabledKey)
        defaults.set(true, forKey: "morningBriefingEnabled")
        await engine(center).evaluateThresholds(for: [snapshot()])
        let enabled = await center.requests
        XCTAssertEqual(enabled.count, 1)
    }

    func testDailyPersistenceAcrossRestartAndNextLocalDay() async {
        let center = MorningCenter()
        let first = engine(center)
        await first.evaluateThresholds(for: [snapshot()])
        await first.evaluateThresholds(for: [snapshot()])
        await engine(center).evaluateThresholds(for: [snapshot()])
        let dayOne = await center.requests
        XCTAssertEqual(dayOne.count, 1)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
        await engine(center, time: tomorrow).evaluateThresholds(for: [snapshot(time: tomorrow)])
        let after = await center.requests
        XCTAssertEqual(after.count, 2)
    }

    func testExistingSwitchesSuppressMorning() async {
        for key in [NotificationEngine.notificationsEnabledKey, BurnNudgePolicy.enabledKey] {
            defaults.set(false, forKey: key)
            let center = MorningCenter()
            await engine(center).evaluateThresholds(for: [snapshot()])
            let sent = await center.requests
            let asked = await center.authorizationCount
            XCTAssertTrue(sent.isEmpty)
            XCTAssertEqual(asked, 0)
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: "morningBriefingEnabled")
        }
    }

    func testFailedOrDeniedDeliveryCanRetry() async {
        let center = MorningCenter()
        let first = engine(center)
        await center.configure(granted: false, fails: false)
        await first.evaluateThresholds(for: [snapshot()])
        await center.configure(granted: true, fails: true)
        await first.evaluateThresholds(for: [snapshot()])
        await center.configure(granted: true, fails: false)
        await first.evaluateThresholds(for: [snapshot()])
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
    }

    private func burnSnapshot(time: Date, resetIn: TimeInterval, jitter: TimeInterval = 0) -> BurnSnapshot {
        let empty = BurnSnapshot.empty(now: time, calendar: calendar)
        let window = ExpiringHeadroom(providerID: .codex, providerName: "Codex", windowType: .weekly,
                                     bucketKey: "weekly", usedPercent: 36,
                                     resetAt: time.addingTimeInterval(resetIn + jitter),
                                     observedAt: time, confidence: .providerReported)
        return BurnSnapshot(generatedAt: time, today: empty.today, streak: empty.streak, expiring: [window],
                            records: empty.records, leaderboard: [], badges: [], recentWindows: [], tier: nil,
                            monthValueMultiple: nil, moments: [])
    }

    func testMorningSuppressesSameDayResetNudgeAcrossRestartAndJitter() async {
        let center = MorningCenter()
        await engine(center).evaluateThresholds(for: [snapshot(resetIn: 8 * 3600)])
        let afternoon = now.addingTimeInterval(3 * 3600)
        await engine(center, time: afternoon).evaluateBurn(
            burnSnapshot(time: afternoon, resetIn: 5 * 3600, jitter: 1), calendar: calendar)
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent.first?.body.contains("unused") == true)
    }

    func testResetNudgeSuppressesMorningForSameWindowOnlyThatDay() async {
        let center = MorningCenter()
        await engine(center).evaluateBurn(burnSnapshot(time: now, resetIn: 5 * 3600), calendar: calendar)
        await engine(center).evaluateThresholds(for: [snapshot(resetIn: 5 * 3600 + 1)])
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent.first?.body.contains("Burn it") == true)
    }

    func testConcurrentRefreshesDeliverOneMorning() async {
        let center = MorningCenter()
        let first = engine(center)
        let input = [snapshot()]
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<10 { group.addTask { await first.evaluateThresholds(for: input) } }
        }
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
    }
}

extension MorningBriefingTests {
    func testMorningCommandCategoryAndExactPasteboardCopy() async {
        let center = MorningCenter()
        await engine(center).evaluateMorning(for: [snapshot()])
        let sent = await center.requests
        XCTAssertEqual(sent.first?.categoryIdentifier, MorningCommand.category)
        XCTAssertEqual(sent.first?.command, "codex")
        await MainActor.run {
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            XCTAssertTrue(MorningCommand.copy(action: MorningCommand.action, command: sent.first?.command,
                                              pasteboard: pasteboard))
            XCTAssertEqual(pasteboard.string(forType: .string), "codex")
            XCTAssertFalse(MorningCommand.copy(action: UNNotificationDefaultActionIdentifier,
                                               command: "claude", pasteboard: pasteboard))
            XCTAssertEqual(pasteboard.string(forType: .string), "codex")
        }
    }

    func testUninstalledPlanHasNoCommandAction() async {
        var input = snapshot()
        input.availability = .notInstalled
        let center = MorningCenter()
        await engine(center).evaluateMorning(for: [input])
        let sent = await center.requests
        XCTAssertNil(sent.first?.command)
        XCTAssertTrue(sent.first?.categoryIdentifier.isEmpty ?? true)
    }

}

private struct MorningClock: Clock {
    let time: Date
    func now() -> Date { time }
}

private actor MorningCenter: UserNotificationCenter {
    private(set) var requests: [NotificationRequest] = []
    private(set) var authorizationCount = 0
    private var granted = true
    private var fails = false
    func configure(granted: Bool, fails: Bool) { self.granted = granted; self.fails = fails }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        authorizationCount += 1
        await Task.yield()
        return granted
    }
    func add(request: NotificationRequest) async throws {
        if fails { throw CocoaError(.fileWriteUnknown) }
        requests.append(request)
    }
}

extension MorningBriefingTests {
    func testDemoWeeklyNotificationSendsExactDollarTitleAndBody() async {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let morning = utc.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 8))!
        for (key, value) in DemoFixture.defaults { defaults.set(value, forKey: key) }
        let input = DemoFixture.snapshots(now: morning, calendar: utc).map { snapshot in
            ProviderSnapshot(providerID: snapshot.providerID, displayName: snapshot.displayName,
                             authStatus: snapshot.authStatus,
                             quotaWindows: snapshot.quotaWindows.filter { $0.type == .weekly },
                             todayUsage: snapshot.todayUsage, weekUsage: snapshot.weekUsage)
        }
        let center = MorningCenter()
        await engine(center, time: morning).evaluateMorning(for: input, calendar: utc)
        let sent = await center.requests
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.title, "Tokei")
        XCTAssertEqual(sent.first?.body,
                       "Codex weekly: 64% unused (about $3 of $5 this week), resets Tue 08:00. " +
                       "Route today's work to Codex.")
    }
}

extension MorningBriefingTests {
    func testWeeklyPlanWinsOverMoreUnusedFiveHourWindow() throws {
        let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: [
            snapshot(used: 23, type: .fiveHour, resetIn: 41 * 60), snapshot(used: 36)
        ], now: now))
        XCTAssertEqual(briefing.window.windowType, .weekly)
        XCTAssertTrue(briefing.body.hasPrefix("Codex weekly: 64% unused, resets "))
    }

    func testMonthlyPlanWinsOverMoreUnusedDailyWindow() throws {
        let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: [
            snapshot(used: 10, type: .daily), snapshot(used: 50, type: .monthly)
        ], now: now))
        XCTAssertEqual(briefing.window.windowType, .monthly)
    }

    func testFiveHourFallbackWhenLongerPlansDoNotQualify() throws {
        let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: [
            snapshot(used: 23, type: .fiveHour, resetIn: 41 * 60),
            snapshot(used: 61), snapshot(type: .monthly, resetIn: 8 * 86_400)
        ], now: now))
        XCTAssertEqual(briefing.window.windowType, .fiveHour)
        XCTAssertTrue(briefing.body.hasPrefix("Codex 5-hour: 77% unused, resets "))
    }
    func testPopoverWasteSentenceMatchesBriefingWithoutRouteAdvice() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        utc.locale = Locale(identifier: "en_US_POSIX")
        let instant = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 8)))
        let briefing = try XCTUnwrap(MorningBriefing.make(
            snapshots: [snapshot(used: 38, time: instant)], now: instant, calendar: utc))
        XCTAssertEqual(briefing.wasteSentence, "Codex weekly: 62% unused, resets Tue 08:00.")
        XCTAssertEqual(briefing.body, briefing.wasteSentence + " Route today's work to Codex.")
    }

    func testPopoverWasteSentenceAbsentForStaleOrNonqualifyingSnapshots() {
        for input in [[], [snapshot(age: 1800)], [snapshot(age: nil)], [snapshot(used: 61)]] {
            XCTAssertNil(MorningBriefing.make(snapshots: input, now: now)?.wasteSentence)
        }
        let input = [snapshot()]
        XCTAssertNotNil(MorningBriefing.make(snapshots: input, now: now)?.wasteSentence)
        XCTAssertNil(MorningBriefing.make(snapshots: input, now: now.addingTimeInterval(1800))?.wasteSentence)
    }
}


extension MorningBriefingTests {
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
        let center = MorningCenter()
        // Friday/Saturday share a week; Sunday/Monday prove the user's Monday week boundary.
        for offset in [-2, -1, 0, 1] {
            let instant = try XCTUnwrap(monday.date(byAdding: .day, value: offset, to: sunday))
            await engine(center, time: instant).evaluateMorning(for: [snapshot(time: instant)], calendar: monday,
                samples: [capacityReading(at: instant), capacityReading(.codex, 54, at: instant.addingTimeInterval(-8 * 86_400))])
        }
        let sent = await center.requests
        XCTAssertEqual(sent.count, 4)
        XCTAssertTrue(sent[0].body.hasSuffix("Last 7 days: 62% of your paid plans used; up from 54% the week before."))
        XCTAssertFalse(sent[1].body.contains("Last 7 days:"))
        XCTAssertFalse(sent[2].body.contains("Last 7 days:"))
        XCTAssertTrue(sent[3].body.contains("Last 7 days:"))
    }

    func testWeeklyCapacityFailedAndDeniedDeliveryKeepSummaryForRetry() async {
        let center = MorningCenter()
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
        let center = MorningCenter()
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

    func testWeeklyCapacityPartialCoverageUsesOverviewComparison() async {
        let center = MorningCenter()
        let samples = [capacityReading(at: now), capacityReading(.claudeCode, 98, at: now),
                       capacityReading(.codex, 54, at: now.addingTimeInterval(-8 * 86_400))]
        await engine(center).evaluateMorning(for: [snapshot(), snapshot(.claudeCode)], samples: samples)
        let sent = await center.requests
        XCTAssertTrue(sent.first?.body.hasSuffix("Last 7 days: 80% of your paid plans used; " +
            "on the plans measured both weeks: 62%, up from 54%.") == true)
    }
}
