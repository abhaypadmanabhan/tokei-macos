import AppKit
import UserNotifications
import XCTest
@testable import AIUsageDashboardCore

final class LimitWarningRouteTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        suite = "LimitWarningRouteTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: MorningBriefing.enabledKey)
        defaults.set(false, forKey: "predictiveQuotaWarningsEnabled")
        defaults.set([100], forKey: "notificationThresholds.claude_code")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
    }

    private func window(_ provider: ProviderID, used: Double, age: TimeInterval = 0,
                        bucket: String? = nil) -> QuotaWindow {
        QuotaWindow(providerID: provider, type: .weekly, used: used, limit: 100,
                    resetAt: now.addingTimeInterval(12 * 3600), confidence: .providerReported,
                    source: "fixture", bucketKey: bucket, observedAt: now.addingTimeInterval(-age),
                    windowDuration: 24 * 3600)
    }

    private func snapshot(_ provider: ProviderID, used: Double, age: TimeInterval = 0,
                          bucket: String? = nil, availability: ProviderAvailability = .installed,
                          accounts: [ProviderAccountUsage]? = nil) -> ProviderSnapshot {
        ProviderSnapshot(providerID: provider, displayName: provider == .claudeCode ? "Claude Code" : provider.rawValue,
                         authStatus: .authenticated,
                         quotaWindows: [window(provider, used: used, age: age, bucket: bucket)],
                         todayUsage: .unavailable, weekUsage: .unavailable, accounts: accounts,
                         headlineAccountID: accounts?.first?.id, availability: availability)
    }

    private func deliver(_ snapshots: [ProviderSnapshot]) async -> [NotificationRequest] {
        defaults.removeObject(forKey: "notificationThresholdFiredKeys")
        defaults.removeObject(forKey: "predictiveQuotaWarningFiredKeys")
        let center = LimitWarningCenter()
        let engine = NotificationEngine(notificationCenter: center, clock: LimitWarningClock(time: now),
                                        userDefaults: defaults, helperIsCurrent: { false })
        await engine.evaluateThresholds(for: snapshots)
        return center.requests
    }

    func testExhaustedWarningNamesReadyPlanAndCarriesCopyCommand() async throws {
        let requests = await deliver([snapshot(.claudeCode, used: 100), snapshot(.codex, used: 38)])
        let warning = try XCTUnwrap(requests.first)
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(warning.body.hasPrefix("Claude Code weekly window at 100% — resets "))
        XCTAssertTrue(warning.body.hasSuffix(". Codex is ready: 62% unused."))
        XCTAssertEqual(warning.command, "codex")
        XCTAssertEqual(warning.categoryIdentifier, MorningCommand.category)
        XCTAssertTrue(warning.identifier.hasPrefix("quota_limit|"))
    }

    func testEightyPercentKeepsExistingTextAndNoCommand() async throws {
        defaults.set([80], forKey: "notificationThresholds.claude_code")
        let requests = await deliver([snapshot(.claudeCode, used: 80), snapshot(.codex, used: 38)])
        let warning = try XCTUnwrap(requests.first)
        XCTAssertTrue(warning.body.hasPrefix("Claude Code weekly window at 80% — resets "))
        XCTAssertFalse(warning.body.contains("is ready"))
        XCTAssertNil(warning.command)
    }

    func testPredictionNamesAlternativeInsteadOfPlanThatWillRunOut() async throws {
        defaults.set(true, forKey: "predictiveQuotaWarningsEnabled")
        let requests = await deliver([snapshot(.claudeCode, used: 75), snapshot(.codex, used: 38)])
        let warning = try XCTUnwrap(requests.first)
        XCTAssertTrue(warning.body.hasPrefix("Claude Code weekly runs out around "))
        XCTAssertTrue(warning.body.hasSuffix("before it resets. Codex is ready: 62% unused."))
        XCTAssertEqual(warning.command, "codex")
        XCTAssertTrue(warning.identifier.hasPrefix("quota_prediction|"))
    }

    func testPredictionDoesNotRecommendItsOwnRoomyPlan() async throws {
        defaults.set(true, forKey: "predictiveQuotaWarningsEnabled")
        let requests = await deliver([snapshot(.claudeCode, used: 75)])
        let warning = try XCTUnwrap(requests.first)
        XCTAssertTrue(warning.body.hasSuffix("before it resets."))
        XCTAssertNil(warning.command)
    }

    func testNoReadyPlanOrStaleReadingsKeepExistingText() async throws {
        for input in [[snapshot(.claudeCode, used: 100)],
                      [snapshot(.claudeCode, used: 100), snapshot(.codex, used: 90)],
                      [snapshot(.claudeCode, used: 100), snapshot(.codex, used: 38, age: 3600)],
                      [snapshot(.claudeCode, used: 100, age: 3600), snapshot(.codex, used: 38)]] {
            let requests = await deliver(input)
            let warning = try XCTUnwrap(requests.first)
            XCTAssertFalse(warning.body.contains("is ready"))
            XCTAssertFalse(warning.body.contains("nothing available"))
            XCTAssertNil(warning.command)
        }
    }

    func testBriefingExclusionsApply() async throws {
        for key in ["routingExcludedProviderIDs", "provider_hidden_codex"] {
            if key == "routingExcludedProviderIDs" {
                defaults.set(["codex"], forKey: key)
            } else {
                defaults.set(true, forKey: key)
            }
            let requests = await deliver([snapshot(.claudeCode, used: 100), snapshot(.codex, used: 38)])
            let warning = try XCTUnwrap(requests.first)
            XCTAssertFalse(warning.body.contains("is ready"))
            XCTAssertNil(warning.command)
            defaults.removeObject(forKey: key)
        }
    }

    func testSharedPoolCannotBeAlternativeEvenWithConflictingReading() async throws {
        defaults.set([100], forKey: "notificationThresholds.grok")
        let requests = await deliver([
            snapshot(.grok, used: 100, bucket: SharedQuotaPool.superGrokBucketKey),
            snapshot(.cursor, used: 20, bucket: SharedQuotaPool.superGrokBucketKey),
            snapshot(.codex, used: 38)
        ])
        let warning = try XCTUnwrap(requests.first)
        XCTAssertTrue(warning.body.hasSuffix(". Codex is ready: 62% unused."))
        XCTAssertEqual(warning.command, "codex")
    }

    func testSecondAccountIsNamedAndBareCommandExplainsAccountSelection() async throws {
        let accounts = [
            ProviderAccountUsage(id: "busy", accountID: "busy", label: "Personal",
                                 quotaWindows: [window(.claudeCode, used: 100)], todayUsage: .unavailable,
                                 quotaStatus: .eligible),
            ProviderAccountUsage(id: "ready", accountID: "ready", label: "Work",
                                 quotaWindows: [window(.claudeCode, used: 38)], todayUsage: .unavailable,
                                 quotaStatus: .eligible)
        ]
        let requests = await deliver([snapshot(.claudeCode, used: 100, accounts: accounts)])
        let warning = try XCTUnwrap(requests.first)
        XCTAssertTrue(warning.body.contains("Claude Code (Work) is ready: 62% unused."))
        XCTAssertTrue(warning.body.hasSuffix("Choose the account in the agent; this command does not select it."))
        XCTAssertEqual(warning.command, "claude")
    }

    func testAgentNotInstalledKeepsAdviceWithoutCopyCommand() async throws {
        let requests = await deliver([snapshot(.claudeCode, used: 100),
                                      snapshot(.codex, used: 38, availability: .notInstalled)])
        let warning = try XCTUnwrap(requests.first)
        XCTAssertTrue(warning.body.hasSuffix("Codex is ready: 62% unused."))
        XCTAssertNil(warning.command)
        XCTAssertEqual(warning.categoryIdentifier, "")
    }

    @MainActor
    func testOnlyNewWarningIdentifiersCanCopyAllowlistedCommand() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        for identifier in ["quota_limit|demo", "quota_prediction|demo"] {
            XCTAssertEqual(MorningCommand.response(action: MorningCommand.action, identifier: identifier,
                                                   command: "codex", pasteboard: pasteboard)?.body, "Copied")
            XCTAssertEqual(pasteboard.string(forType: .string), "codex")
            XCTAssertNil(MorningCommand.response(action: MorningCommand.action, identifier: identifier,
                                                 command: "codex; echo bad", pasteboard: pasteboard))
        }
        for identifier in ["predictive_demo", "claude_code_80_demo", "quota_demo", "quota_limit_demo"] {
            XCTAssertNil(MorningCommand.response(action: MorningCommand.action, identifier: identifier,
                                                 command: "codex", pasteboard: pasteboard))
        }
    }
}

private struct LimitWarningClock: Clock {
    let time: Date
    func now() -> Date { time }
}

private final class LimitWarningCenter: UserNotificationCenter, @unchecked Sendable {
    var requests: [NotificationRequest] = []
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { true }
    func add(request: NotificationRequest) async throws { requests.append(request) }
}
