import XCTest
import UserNotifications
@testable import AIUsageDashboardCore

final class MorningPickOutcomeTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    private let start = Date(timeIntervalSince1970: 1_797_321_600) // Fixed UTC morning.
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }

    override func setUpWithError() throws {
        suite = "morning-outcome-" + UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(0, forKey: MorningBriefing.hourKey)
        defaults.set(start, forKey: "morningCapacitySummaryDeliveredAt")
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func snapshot(_ time: Date, used: Double = 38, provider: ProviderID = .codex,
                          bucket: String = "weekly", reset: Date? = nil, account: String? = nil,
                          observed: Date? = nil, confidence: MetricConfidence = .providerReported) -> ProviderSnapshot {
        // Unknown duration isolates outcome rules from the separate pace-based candidate policy.
        let window = QuotaWindow(providerID: provider, type: .weekly, used: used, limit: 100,
                                 resetAt: reset ?? start.addingTimeInterval(3 * 86_400),
                                 confidence: confidence, source: "fixture", bucketKey: bucket,
                                 observedAt: observed ?? time, windowDuration: 0)
        let accounts = account.map { [ProviderAccountUsage(id: $0, accountID: $0, label: $0, quotaWindows: [window],
                                                           todayUsage: .unavailable, quotaStatus: .eligible)] }
        return ProviderSnapshot(providerID: provider, displayName: provider == .codex ? "Codex" : "Claude Code",
                                authStatus: .authenticated, quotaWindows: [window],
                                todayUsage: .unavailable, weekUsage: .unavailable, accounts: accounts)
    }

    @discardableResult
    private func deliver(_ time: Date, _ snapshots: [ProviderSnapshot], samples: [QuotaSample] = [],
                         fails: Bool = false, granted: Bool = true) async -> String? {
        let center = OutcomeCenter(fails: fails, granted: granted)
        let engine = NotificationEngine(notificationCenter: center, clock: OutcomeClock(time: time),
                                        userDefaults: defaults)
        await engine.evaluateMorning(for: snapshots, calendar: calendar, samples: samples)
        return await center.body
    }

    private func requiredBody(_ time: Date, _ snapshots: [ProviderSnapshot], samples: [QuotaSample] = [],
                              fails: Bool = false) async throws -> String {
        let body = await deliver(time, snapshots, samples: samples, fails: fails)
        return try XCTUnwrap(body)
    }

    private func seed(account: String? = nil, reset: Date? = nil) async {
        await deliver(start, [snapshot(start, reset: reset, account: account)])
    }

    func testDecreaseComparedAcrossRestartEvenBelowMorningCandidateThreshold() async throws {
        await seed()
        let tomorrow = start.addingTimeInterval(86_400)
        let body = try await requiredBody(tomorrow, [snapshot(tomorrow, used: 65),
                                                  snapshot(tomorrow, used: 40, provider: .claudeCode)])
        XCTAssertTrue(body.contains("Yesterday's pick, Codex weekly, went from 62% to 35% unused."), body)
    }

    func testSamePickStillUnusedIsNamedOnce() async throws {
        await seed()
        let tomorrow = start.addingTimeInterval(86_400)
        let body = try await requiredBody(tomorrow, [snapshot(tomorrow)])
        XCTAssertTrue(body.contains("Codex weekly is still 62% unused."), body)
        XCTAssertEqual(body.components(separatedBy: "Codex weekly").count - 1, 1)
        XCTAssertTrue(body.contains("Route today's work"))
    }

    func testSamePickDecreaseIsNamedOnce() async throws {
        await seed()
        let tomorrow = start.addingTimeInterval(86_400)
        let body = try await requiredBody(tomorrow, [snapshot(tomorrow, used: 50)])
        XCTAssertTrue(body.contains("went from 62% to 50% unused."), body)
        XCTAssertEqual(body.components(separatedBy: "Codex weekly").count - 1, 1)
    }

    func testFailedAndDeniedInitialDeliverySaveNoPick() async throws {
        for denied in [false, true] {
            defaults.removePersistentDomain(forName: suite)
            await deliver(start, [snapshot(start)], fails: !denied, granted: !denied)
            let tomorrow = start.addingTimeInterval(86_400)
            let body = try await requiredBody(tomorrow, [snapshot(tomorrow, used: 50)])
            XCTAssertFalse(body.contains("Yesterday's pick"), body)
            XCTAssertFalse(body.contains("still"), body)
        }
    }

    func testFailedNextDeliveryKeepsPickForSuccessfulRetry() async throws {
        await seed()
        let tomorrow = start.addingTimeInterval(86_400)
        await deliver(tomorrow, [snapshot(tomorrow, used: 50)], fails: true)
        let body = try await requiredBody(tomorrow, [snapshot(tomorrow, used: 55)])
        XCTAssertTrue(body.contains("went from 62% to 45% unused."), body)
    }

    func testConsumedPickIsReplacedByNextDeliveredPick() async throws {
        await seed()
        let tomorrow = start.addingTimeInterval(86_400)
        await deliver(tomorrow, [snapshot(tomorrow, used: 65), snapshot(tomorrow, provider: .claudeCode)])
        let later = start.addingTimeInterval(2 * 86_400)
        let body = try await requiredBody(later, [snapshot(later, used: 70),
                                                                     snapshot(later, used: 50, provider: .claudeCode)])
        XCTAssertTrue(body.contains("Yesterday's pick, Claude Code weekly"), body)
        XCTAssertFalse(body.contains("Codex weekly"), body)
    }

    func test48HourBoundaryAndExpiry() async throws {
        await seed()
        let boundary = start.addingTimeInterval(48 * 3600)
        let body = try await requiredBody(boundary, [snapshot(boundary, used: 50)], fails: true)
        XCTAssertTrue(body.contains("went from 62% to 50% unused."), body)
        let later = boundary.addingTimeInterval(1)
        let expired = try await requiredBody(later, [snapshot(later, used: 50)])
        XCTAssertFalse(expired.contains("Yesterday's pick"), expired)
    }

    func testHiddenOrRoutingExcludedPreviousPickIsNotNamed() async throws {
        for hidden in [false, true] {
            defaults.removeObject(forKey: "burnNotificationState")
            defaults.removeObject(forKey: "provider_hidden_\(ProviderID.codex.rawValue)")
            defaults.removeObject(forKey: RoutingPreferences.excludedProvidersKey)
            await seed()
            if hidden { defaults.set(true, forKey: "provider_hidden_\(ProviderID.codex.rawValue)") } else {
                RoutingPreferences.save([.codex], in: defaults)
            }
            let tomorrow = start.addingTimeInterval(86_400)
            let body = try await requiredBody(tomorrow, [snapshot(tomorrow),
                                                                            snapshot(tomorrow, provider: .claudeCode)])
            XCTAssertFalse(body.contains("Codex"), body)
        }
    }

    func testDoesNotCompareOtherProviderAccountBucketOrUntrustedReading() async throws {
        await seed(account: "first")
        let tomorrow = start.addingTimeInterval(86_400)
        for other in [snapshot(tomorrow, account: "second"), snapshot(tomorrow, bucket: "other", account: "first"),
                      snapshot(tomorrow, provider: .claudeCode, account: "first"),
                      snapshot(tomorrow, account: "first", observed: tomorrow.addingTimeInterval(-1800)),
                      snapshot(tomorrow, account: "first", observed: tomorrow.addingTimeInterval(1)),
                      snapshot(tomorrow, account: "first", confidence: .estimated)] {
            let body = try await requiredBody(tomorrow, [other, snapshot(tomorrow, provider: .claudeCode)], fails: true)
            XCTAssertFalse(body.contains("Yesterday's pick"), body)
            XCTAssertFalse(body.contains("still"), body)
        }
    }

    func testResetUsesLastMatchingStoredReadingNotNewCycle() async throws {
        let reset = start.addingTimeInterval(12 * 3600)
        await seed(account: "first", reset: reset)
        let tomorrow = start.addingTimeInterval(86_400)
        func sample(_ time: Date, used: Double, account: String = "first", bucket: String = "weekly",
                    cycle: Date? = nil) -> QuotaSample {
            QuotaSample(providerID: .codex, accountID: account, windowType: .weekly, bucketKey: bucket,
                        usedPercent: used, used: used, limit: 100, resetAt: cycle ?? reset, sampledAt: time)
        }
        let samples = [sample(start.addingTimeInterval(100), used: 50),
                       sample(reset.addingTimeInterval(-1), used: 80),
                       sample(reset.addingTimeInterval(-2), used: 99, account: "second"),
                       sample(reset.addingTimeInterval(-0.5), used: 99, bucket: "other"),
                       sample(tomorrow, used: 10, cycle: tomorrow.addingTimeInterval(86_400))]
        let body = try await requiredBody(tomorrow, [snapshot(tomorrow, account: "first")], samples: samples)
        XCTAssertTrue(body.contains("Yesterday's pick, Codex weekly, ended at 20% unused."), body)
        XCTAssertEqual(body.components(separatedBy: "Codex weekly").count - 1, 1)
    }

    func testResetHistorySupportsDefaultBucketAndPreDeliveryReading() async throws {
        let reset = start.addingTimeInterval(3600)
        let oldWindow = QuotaWindow(providerID: .codex, type: .weekly, used: 38, limit: 100,
                                    resetAt: reset, confidence: .providerReported, source: "fixture", observedAt: start)
        let old = ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
                                   quotaWindows: [oldWindow], todayUsage: .unavailable, weekUsage: .unavailable)
        await deliver(start, [old])
        let tomorrow = start.addingTimeInterval(86_400)
        let sample = QuotaSample(providerID: .codex, windowType: .weekly, bucketKey: "codex_weekly",
                                 usedPercent: 38, used: 38, limit: 100, resetAt: reset,
                                 sampledAt: start.addingTimeInterval(-1))
        let body = try await requiredBody(tomorrow, [snapshot(tomorrow)], samples: [sample])
        XCTAssertTrue(body.contains("ended at 62% unused."), body)
    }

    func testResetNeverGuessesAnAliasForAnExplicitBucket() async throws {
        let reset = start.addingTimeInterval(3600)
        await seed(reset: reset) // An explicit "weekly" bucket, not the absent-key default.
        let tomorrow = start.addingTimeInterval(86_400)
        let otherBucket = QuotaSample(providerID: .codex, windowType: .weekly, bucketKey: "codex_weekly",
                                      usedPercent: 80, used: 80, limit: 100, resetAt: reset, sampledAt: start)
        let body = try await requiredBody(tomorrow, [snapshot(tomorrow)], samples: [otherBucket])
        XCTAssertFalse(body.contains("ended at"), body)
    }

    func testResetOutcomeSurvivesHistoryPersistencePrecision() async throws {
        let reset = start.addingTimeInterval(3600.75)
        await seed(reset: reset)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let observed = reset.addingTimeInterval(-60)
        let writer = QuotaSeriesStore(now: { observed }, directory: folder)
        await writer.append(from: [snapshot(observed, used: 80, reset: reset)])
        let restored = QuotaSeriesStore(directory: folder)
        let samples = await restored.allSamples()
        XCTAssertEqual(samples.first?.resetAt, start.addingTimeInterval(3600))
        let tomorrow = start.addingTimeInterval(86_400)
        let body = try await requiredBody(tomorrow, [snapshot(tomorrow)], samples: samples)
        XCTAssertTrue(body.contains("ended at 20% unused."), body)
    }

    func testSameAccountCurrentReadingAndChangedResetAreDistinguished() async throws {
        await seed(account: "first")
        let tomorrow = start.addingTimeInterval(86_400)
        let body = try await requiredBody(tomorrow, [snapshot(tomorrow, used: 50, account: "first")], fails: true)
        XCTAssertTrue(body.contains("went from 62% to 50% unused."), body)
        let changed = snapshot(tomorrow, reset: start.addingTimeInterval(4 * 86_400), account: "first")
        let unknown = try await requiredBody(tomorrow, [changed])
        XCTAssertFalse(unknown.contains("Yesterday's pick"), unknown)
        XCTAssertFalse(unknown.contains("still"), unknown)
    }

    private func unidentifiedAccount(_ time: Date, reset: Date? = nil) -> ProviderSnapshot {
        let source = snapshot(time, reset: reset)
        let account = ProviderAccountUsage(id: "unidentified", label: "Unknown", quotaWindows: source.quotaWindows,
                                           todayUsage: .unavailable, quotaStatus: .eligible)
        return ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
                                quotaWindows: source.quotaWindows, todayUsage: .unavailable,
                                weekUsage: .unavailable, accounts: [account])
    }

    func testUnknownAccountCannotUseLegacyUnownedHistory() async throws {
        let reset = start.addingTimeInterval(3600)
        await deliver(start, [unidentifiedAccount(start, reset: reset)])
        let legacy = QuotaSample(providerID: .codex, windowType: .weekly, bucketKey: "weekly",
                                 usedPercent: 80, used: 80, limit: 100, resetAt: reset, sampledAt: start)
        let tomorrow = start.addingTimeInterval(86_400)
        let body = try await requiredBody(tomorrow, [snapshot(tomorrow)], samples: [legacy])
        XCTAssertFalse(body.contains("ended at"), body)
    }

    func testDeliveredUnknownAccountConsumesEarlierKnownPick() async throws {
        await seed(account: "first")
        let tomorrow = start.addingTimeInterval(86_400)
        await deliver(tomorrow, [unidentifiedAccount(tomorrow)])
        let later = start.addingTimeInterval(2 * 86_400)
        let body = try await requiredBody(later, [snapshot(later, used: 50, account: "first")])
        XCTAssertFalse(body.contains("Yesterday's pick"), body)
        XCTAssertFalse(body.contains("still"), body)
    }

    func testResetWithoutMatchingHistorySaysNothing() async throws {
        await seed(reset: start.addingTimeInterval(3600))
        let tomorrow = start.addingTimeInterval(86_400)
        let body = try await requiredBody(tomorrow, [snapshot(tomorrow)])
        XCTAssertFalse(body.contains("Yesterday's pick"), body)
        XCTAssertFalse(body.contains("ended at"), body)
    }

    func testWeeklySummaryTakesPrecedenceAndConsumesPreviousPick() async throws {
        await seed()
        defaults.removeObject(forKey: "morningCapacitySummaryDeliveredAt")
        let tomorrow = start.addingTimeInterval(86_400)
        let sample = QuotaSample(providerID: .codex, windowType: .weekly, bucketKey: "weekly",
                                 usedPercent: 50, used: 50, limit: 100,
                                 resetAt: start.addingTimeInterval(3 * 86_400), sampledAt: tomorrow)
        let body = try await requiredBody(tomorrow, [snapshot(tomorrow, used: 50)], samples: [sample])
        XCTAssertFalse(body.contains("Yesterday's pick"), body)
        XCTAssertFalse(body.contains("still"), body)
        XCTAssertTrue(body.contains("Last 7 days:"), body)
        let later = start.addingTimeInterval(2 * 86_400)
        let next = try await requiredBody(later, [snapshot(later, used: 55)])
        XCTAssertTrue(next.contains("went from 50% to 45% unused."), next)
    }
}
extension MorningPickOutcomeTests {
    func testVerifierOneSecondResetJitterCurrentReading() async throws {
        let reset = start.addingTimeInterval(3 * 86_400)
        await seed()
        let tomorrow = start.addingTimeInterval(86_400)
        let body = try await requiredBody(tomorrow, [snapshot(tomorrow, used: 50, reset: reset.addingTimeInterval(1))])
        XCTAssertTrue(body.contains("went from 62% to 50% unused."), body)
    }

    func testVerifierOneSecondResetJitterEndedWindow() async throws {
        let reset = start.addingTimeInterval(12 * 3600)
        await seed(reset: reset)
        let tomorrow = start.addingTimeInterval(86_400)
        func sample(_ jitter: TimeInterval, _ used: Double, _ before: TimeInterval) -> QuotaSample {
            QuotaSample(providerID: .codex, windowType: .weekly, bucketKey: "weekly", usedPercent: used, used: used,
                        limit: 100, resetAt: reset.addingTimeInterval(jitter),
                        sampledAt: reset.addingTimeInterval(-before))
        }
        let body = try await requiredBody(tomorrow, [snapshot(tomorrow, reset: start.addingTimeInterval(8 * 86_400))],
                                          samples: [sample(0, 38, 43_200), sample(1, 80, 60)])
        XCTAssertTrue(body.contains("ended at 20% unused."), body)
    }

    func testCurrentResetDriftBoundary() async throws {
        let reset = start.addingTimeInterval(3 * 86_400)
        let tomorrow = start.addingTimeInterval(86_400)
        for drift: TimeInterval in [-601, -600, 600, 601] {
            await seed()
            let body = try await requiredBody(tomorrow, [snapshot(tomorrow, used: 50,
                                                                 reset: reset.addingTimeInterval(drift))], fails: true)
            XCTAssertEqual(body.contains("went from 62% to 50% unused."), abs(drift) == 600, body)
        }
    }

    func testEndedResetDriftBoundary() async throws {
        let reset = start.addingTimeInterval(12 * 3600)
        let tomorrow = start.addingTimeInterval(86_400)
        for drift: TimeInterval in [-601, -600, 600, 601] {
            await seed(reset: reset)
            let sample = QuotaSample(providerID: .codex, windowType: .weekly, bucketKey: "weekly",
                                     usedPercent: 80, used: 80, limit: 100,
                                     resetAt: reset.addingTimeInterval(drift), sampledAt: reset.addingTimeInterval(-60))
            let body = try await requiredBody(tomorrow, [snapshot(tomorrow)], samples: [sample], fails: true)
            XCTAssertEqual(body.contains("ended at 20% unused."), abs(drift) == 600, body)
        }
    }
}

private struct OutcomeClock: Clock {
    let time: Date
    func now() -> Date { time }
}

private actor OutcomeCenter: UserNotificationCenter {
    let fails: Bool
    let granted: Bool
    private(set) var body: String?
    init(fails: Bool, granted: Bool) { self.fails = fails; self.granted = granted }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { granted }
    func add(request: NotificationRequest) async throws {
        body = request.body
        if fails { throw CocoaError(.fileWriteUnknown) }
    }
}

extension MorningPickOutcomeTests {
    func testAfternoonStillUnusedAfterSixHours() async throws {
        await seed()
        let afternoon = start.addingTimeInterval(6 * 3600)
        let body = await deliver(afternoon, [snapshot(afternoon)])
        XCTAssertEqual(body, "Codex weekly is still 62% unused, resets in 66 h.")
    }
}


extension MorningPickOutcomeTests {
    func testAfternoonSuppressionRules() async {
        let time = start.addingTimeInterval(6 * 3600)
        for scenario in ["used", "stale", "reset", "excluded", "hidden", "off", "masterOff", "late", "early", "missing", "account"] {
            defaults.removePersistentDomain(forName: suite)
            await seed()
            var now = time
            var input = snapshot(time)
            switch scenario {
            case "used": input = snapshot(time, used: 43)
            case "stale": input = snapshot(time, observed: time.addingTimeInterval(-1800))
            case "reset": input = snapshot(time, reset: time.addingTimeInterval(3600))
            case "excluded": defaults.set([ProviderID.codex.rawValue], forKey: RoutingPreferences.excludedProvidersKey)
            case "hidden": defaults.set(true, forKey: "provider_hidden_\(ProviderID.codex.rawValue)")
            case "off": defaults.set(false, forKey: MorningBriefing.enabledKey)
            case "masterOff": defaults.set(false, forKey: NotificationEngine.notificationsEnabledKey)
            case "late": now = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: time)!; input = snapshot(now)
            case "early": now = time.addingTimeInterval(-1); input = snapshot(now)
            case "missing": defaults.removeObject(forKey: MorningPickOutcome.defaultsKey)
            default: input = snapshot(time, account: "another")
            }
            // Keep the morning cap even when testing a missing pick.
            let body = await deliver(now, [input])
            XCTAssertNil(body, scenario)
        }
    }

    func testAfternoonOnlyOnceAcrossRestartAndRetryAfterFailure() async throws {
        await seed()
        let time = start.addingTimeInterval(6 * 3600)
        _ = await deliver(time, [snapshot(time)], fails: true)
        let first = await deliver(time, [snapshot(time)])
        XCTAssertNotNil(first)
        let second = await deliver(time, [snapshot(time)])
        XCTAssertNil(second)
    }

    func testAfternoonAndLastCallMutuallySuppress() async throws {
        await seed()
        let time = start.addingTimeInterval(6 * 3600)
        let pick = try XCTUnwrap(MorningPickOutcome.load(from: defaults))
        let key = PredictiveQuotaWarning.Key(providerID: pick.providerID, accountID: pick.accountID,
                                             windowType: pick.windowType, bucketKey: pick.bucketKey, resetAt: pick.resetAt)
        var state = BurnNudgeState()
        state.day = calendar.startOfDay(for: time)
        state.morningDay = state.day
        state.windows.insert(key)
        defaults.set(try JSONEncoder().encode(state), forKey: "burnNotificationState")
        let body = await deliver(time, [snapshot(time)])
        XCTAssertNil(body)
        state.windows = []
        defaults.set(try JSONEncoder().encode(state), forKey: "burnNotificationState")
        let sent = await deliver(time, [snapshot(time)])
        XCTAssertNotNil(sent)
        let saved = try XCTUnwrap(defaults.data(forKey: "burnNotificationState"))
        let after = try JSONDecoder().decode(BurnNudgeState.self, from: saved)
        XCTAssertTrue(after.windows.contains(where: { $0.suppresses(key, now: time) }))
    }
}
