import XCTest
import UserNotifications
@testable import AIUsageDashboardCore

final class MorningBriefingPlanTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "morning-plans-" + UUID().uuidString
    private var now: Date { Date(timeIntervalSince1970: 1_797_321_600) }

    override func setUpWithError() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(0, forKey: MorningBriefing.hourKey)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func snapshot(_ provider: ProviderID = .codex, used: Double = 36,
                          type: QuotaWindowType = .weekly) -> ProviderSnapshot {
        let window = QuotaWindow(providerID: provider, type: type, used: used, limit: 100,
                                 resetAt: now.addingTimeInterval(86_400), confidence: .providerReported,
                                 source: "fixture", observedAt: now, windowDuration: 0)
        return ProviderSnapshot(providerID: provider, displayName: provider == .codex ? "Codex" : "Claude Code",
                                authStatus: .authenticated, quotaWindows: [window],
                                todayUsage: .unavailable, weekUsage: .unavailable)
    }

    private func engine(_ center: PlanMorningCenter) -> NotificationEngine {
        NotificationEngine(notificationCenter: center, clock: PlanMorningClock(time: now), userDefaults: defaults)
    }

    private func plan(_ provider: ProviderID, name: String, used: Double,
                      accounts: [ProviderAccountUsage]? = nil) -> ProviderSnapshot {
        ProviderSnapshot(providerID: provider, displayName: name, authStatus: .authenticated,
                         quotaWindows: snapshot(provider, used: used).quotaWindows,
                         todayUsage: .unavailable, weekUsage: .unavailable, accounts: accounts)
    }

    func testOneWastedPlanKeepsExactBody() throws {
        let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: [snapshot()], now: now))
        XCTAssertEqual(briefing.body, briefing.wasteSentence + " Route today's work to Codex.")
    }

    func testTwoWastedPlansNamesSecondAfterRouteAdvice() throws {
        let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: [
            plan(.grok, name: "Grok", used: 45), snapshot(used: 38)
        ], now: now))
        XCTAssertEqual(briefing.body, briefing.wasteSentence + " " + briefing.routeAdvice +
                       " Also going to waste: Grok (55%).")
        XCTAssertFalse(briefing.wasteSentence.contains("Grok"), "Compact surfaces keep one plan")
    }

    func testThreeWastedPlansRetainsCandidateOrder() throws {
        let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: [
            plan(.copilot, name: "Copilot", used: 52), snapshot(used: 38),
            plan(.grok, name: "Grok", used: 45)
        ], now: now))
        XCTAssertEqual(briefing.body, briefing.wasteSentence + " " + briefing.routeAdvice +
                       " Also going to waste: Grok (55%), Copilot (48%).")
    }

    func testFiveWastedPlansCapsNamesAndCountsRemainder() throws {
        let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: [
            plan(.cursor, name: "Cursor", used: 58), plan(.gemini, name: "Gemini", used: 57),
            plan(.copilot, name: "Copilot", used: 52), plan(.grok, name: "Grok", used: 45),
            snapshot(used: 38)
        ], now: now))
        XCTAssertEqual(briefing.body, briefing.wasteSentence + " " + briefing.routeAdvice +
                       " Also going to waste: Grok (55%), Copilot (48%), and 2 more.")
    }

    func testTwoAccountsOnOneProviderAreSeparatePlans() throws {
        let accounts = [("work", 38.0), ("personal", 45.0)].map { label, used in
            ProviderAccountUsage(id: label, accountID: label, label: label,
                                 quotaWindows: snapshot(used: used).quotaWindows, todayUsage: .unavailable,
                                 quotaStatus: .eligible)
        }
        let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: [
            plan(.codex, name: "Codex", used: 38, accounts: accounts)
        ], now: now))
        XCTAssertTrue(briefing.wasteSentence.hasPrefix("Codex (work) weekly: 62% unused"))
        XCTAssertTrue(briefing.body.hasSuffix(" Also going to waste: Codex (personal) (55%)."))
    }

    func testMultipleWindowsOnEachPlanAreListedOnce() throws {
        let input = [snapshot(used: 38), snapshot(used: 5, type: .fiveHour),
                     snapshot(.claudeCode, used: 45), snapshot(.claudeCode, used: 10, type: .fiveHour)]
        let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: input, now: now))
        XCTAssertEqual(briefing.body, briefing.wasteSentence + " " + briefing.routeAdvice +
                       " Also going to waste: Claude Code (55%).")
    }

    func testDemoOneAndThreePlanBriefingsUseRequestedCount() throws {
        for count in [1, 3] {
            let input = DemoFixture.morningWasteSnapshots(count: count, now: now)
            let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: input, now: now))
            XCTAssertEqual(input.count, count)
            XCTAssertTrue(briefing.wasteSentence.hasPrefix("Codex weekly: 62% unused"))
            if count == 1 {
                XCTAssertEqual(briefing.body, briefing.wasteSentence + " " + briefing.routeAdvice)
            } else {
                XCTAssertTrue(briefing.body.hasSuffix("Also going to waste: Claude Code (55%), Gemini (48%)."))
            }
        }
    }

    func testWeeklySummaryRemainsAfterOtherPlans() throws {
        let input = [snapshot(), snapshot(.claudeCode, used: 50)]
        let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: input, now: now))
        let body = briefing.deliveryBody(snapshots: input, samples: [], now: now, defaults: defaults,
                                        summary: "Last 7 days: 60% of your paid plans used.")
        XCTAssertTrue(body.hasSuffix("Also going to waste: Claude Code (50%). " +
                                     "Last 7 days: 60% of your paid plans used."))
    }

    func testRepeatedPickKeepsOutcomeAndOtherPlans() throws {
        let input = [snapshot(), snapshot(.claudeCode, used: 50)]
        let briefing = try XCTUnwrap(MorningBriefing.make(snapshots: input, now: now))
        briefing.recordDelivery(at: now.addingTimeInterval(-86_400), snapshots: input, in: defaults)
        let body = briefing.deliveryBody(snapshots: input, samples: [], now: now, defaults: defaults, summary: nil)
        XCTAssertEqual(body, "Codex weekly is still 64% unused. " + briefing.routeAdvice +
                       " Also going to waste: Claude Code (50%).")
    }

    func testExcludedAndHiddenPlansNeverAppearAmongExtras() async throws {
        defaults.set(["grok"], forKey: "routingExcludedProviderIDs")
        defaults.set(true, forKey: "provider_hidden_copilot")
        let center = PlanMorningCenter()
        await engine(center).evaluateMorning(for: [
            snapshot(used: 38), plan(.grok, name: "Grok", used: 45),
            plan(.copilot, name: "Copilot", used: 48), snapshot(.claudeCode, used: 50)
        ])
        let sent = await center.requests
        let body = try XCTUnwrap(sent.first?.body)
        XCTAssertFalse(body.contains("Grok"))
        XCTAssertFalse(body.contains("Copilot"))
        XCTAssertTrue(body.hasSuffix(" Also going to waste: Claude Code (50%)."))
    }
}

private struct PlanMorningClock: Clock {
    let time: Date
    func now() -> Date { time }
}

private actor PlanMorningCenter: UserNotificationCenter {
    private(set) var requests: [NotificationRequest] = []
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { true }
    func add(request: NotificationRequest) async throws { requests.append(request) }
}
