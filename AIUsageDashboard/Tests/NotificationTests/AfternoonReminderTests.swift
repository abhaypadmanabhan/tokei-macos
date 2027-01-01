import XCTest
@testable import AIUsageDashboardCore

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
        for scenario in ["used", "stale", "reset", "excluded", "hidden", "off",
                         "masterOff", "late", "early"] {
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
            default: now = time.addingTimeInterval(-1); input = snapshot(now)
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
                                             windowType: pick.windowType, bucketKey: pick.bucketKey,
                                             resetAt: pick.resetAt)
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
