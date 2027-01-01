#if DEBUG
import Foundation
import UserNotifications
import AIUsageDashboardCore

private struct DemoMorningClock: Clock {
    let time: Date
    func now() -> Date { time }
}

/// Record the engine's actual deliveries without touching macOS notification permission.
private actor DemoUnreadableCenter: UserNotificationCenter {
    private(set) var count = 0
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { true }
    func add(request: NotificationRequest) async throws {
        count += 1
        FileHandle.standardError.write(Data(("MORNING-PROOF " + request.body + "\n").utf8))
    }
}

extension DemoFixture {
    /// Demo-only banner proof. Never opens a notification permission prompt or changes saved preferences.
    /// Launch with `-TokeiProofFixture demo -TokeiProofMorning YES`.
    static func showMorningProofIfRequested(samples: [QuotaSample]) async {
        guard isActive else { return }
        if let warning = UserDefaults.standard.string(forKey: "TokeiProofQuotaWarning"),
           ["limit", "prediction"].contains(warning) {
            await showQuotaWarningProof(prediction: warning == "prediction")
        } else if UserDefaults.standard.bool(forKey: "TokeiProofLastCall") {
            await showLastCallProof()
        } else {
            await showMorningProof(samples: samples)
        }
    }

    private static func showMorningProof(samples: [QuotaSample]) async {
        guard UserDefaults.standard.bool(forKey: "TokeiProofMorning") else { return }
        let calendar = Calendar.current
        let morning = max(Date(), calendar.date(bySettingHour: 8, minute: 30, second: 0, of: Date()) ?? Date())
        let samples = DashboardViewModel.demoCapacitySamples(samples)
        let unreadable = UserDefaults.standard.bool(forKey: "TokeiProofMorningUnreadable")
        let weeklyOnly = UserDefaults.standard.bool(forKey: "TokeiProofMorningWeekly")
        let demoSnapshots = snapshots(now: morning)
        var input = weeklyOnly ? demoSnapshots.map { snapshot in
            ProviderSnapshot(providerID: snapshot.providerID, displayName: snapshot.displayName,
                             authStatus: snapshot.authStatus,
                             quotaWindows: snapshot.quotaWindows.filter { $0.type == .weekly },
                             todayUsage: snapshot.todayUsage, weekUsage: snapshot.weekUsage)
        } : demoSnapshots
        let planCount = UserDefaults.standard.integer(forKey: "TokeiProofMorningPlanCount")
        if planCount == 1 || planCount == 3 {
            input = morningWasteSnapshots(count: planCount, now: morning)
        }
        let suite = "tokei-demo-morning-\(ProcessInfo.processInfo.processIdentifier)"
        guard let store = UserDefaults(suiteName: suite) else { return }
        defer { store.removePersistentDomain(forName: suite) }
        // Preserve proof launch arguments when installing the demo's isolated preferences.
        installDefaults(into: store)
        if unreadable {
            await showUnreadableMorningProof(now: morning, store: store)
            return
        }
        let outcome = UserDefaults.standard.string(forKey: "TokeiProofMorningOutcome")
        if outcome == "down" || outcome == "still" {
            let previous = morning.addingTimeInterval(-86_400)
            let old = outcomeSnapshots(now: previous, reset: morning.addingTimeInterval(86_400), used: 38)
            MorningBriefing.make(snapshots: old, now: previous)?.recordDelivery(at: previous, snapshots: old, in: store)
            store.set(morning, forKey: "morningCapacitySummaryDeliveredAt")
            input = outcomeSnapshots(now: morning, reset: morning.addingTimeInterval(86_400),
                                     used: outcome == "down" ? 65 : 38)
        }
        input = UserDefaults.standard.bool(forKey: "TokeiProofMorningSummary")
            ? summarySnapshots(demoSnapshots, now: morning) : input
        let briefing = MorningBriefing.make(snapshots: input, now: morning, calendar: calendar,
                                             planCosts: MaxxerPlanCostStore(defaults: store))
        let summary = outcome == "down" || outcome == "still" ? nil
            : OverviewCapacity(snapshots: input, samples: samples, now: morning).briefingSentence
        guard let body = briefing?.deliveryBody(snapshots: input, samples: samples, now: morning,
                                                defaults: store, summary: summary) ?? summary else { return }
        FileHandle.standardError.write(Data(("MORNING-PROOF " + body + "\n").utf8))
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            FileHandle.standardError.write(Data("FACTORY-BLOCKER notification-permission morning-briefing\n".utf8))
            return
        }
        let engine = NotificationEngine(clock: DemoMorningClock(time: morning), userDefaults: store)
        await engine.evaluateMorning(for: input, calendar: calendar, samples: samples)
    }
    /// One/three-plan notification captures use only fictional, fresh plan readings.
    static func morningWasteSnapshots(count: Int, now: Date) -> [ProviderSnapshot] {
        let plans: [(ProviderID, Double)] = [(.codex, 38), (.claudeCode, 45), (.gemini, 52)]
        return plans.prefix(count).map { provider, used in
            let name: String
            switch provider {
            case .codex: name = "Codex"
            case .claudeCode: name = "Claude Code"
            default: name = "Gemini"
            }
            let window = QuotaWindow(providerID: provider, type: .weekly, used: used, limit: 100,
                                     resetAt: now.addingTimeInterval(86_400), confidence: .providerReported,
                                     source: "demo", observedAt: now, windowDuration: 0)
            return ProviderSnapshot(providerID: provider, displayName: name, authStatus: .authenticated,
                                    quotaWindows: [window], todayUsage: .unavailable, weekUsage: .unavailable)
        }
    }

    /// The real warning delivery/action path with fictional plans and isolated preferences.
    private static func showQuotaWarningProof(prediction: Bool) async {
        let suite = "tokei-demo-quota-warning-\(ProcessInfo.processInfo.processIdentifier)"
        guard let store = UserDefaults(suiteName: suite) else { return }
        defer { store.removePersistentDomain(forName: suite) }
        store.set(false, forKey: MorningBriefing.enabledKey)
        store.set([100], forKey: "notificationThresholds.claude_code")
        store.set(prediction, forKey: "predictiveQuotaWarningsEnabled")
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            FileHandle.standardError.write(Data("FACTORY-BLOCKER notification-permission quota-warning\n".utf8))
            return
        }
        let now = Date()
        let input = morningWasteSnapshots(count: 2, now: now).map { snapshot in
            let window = QuotaWindow(providerID: snapshot.providerID, type: .weekly,
                                     used: snapshot.providerID == .claudeCode ? (prediction ? 75 : 100) : 38,
                                     limit: 100, resetAt: now.addingTimeInterval(12 * 3600),
                                     confidence: .providerReported, source: "demo", observedAt: now,
                                     windowDuration: 24 * 3600)
            return ProviderSnapshot(providerID: snapshot.providerID, displayName: snapshot.displayName,
                                    authStatus: .authenticated, quotaWindows: [window],
                                    todayUsage: .unavailable, weekUsage: .unavailable)
        }
        let engine = NotificationEngine(clock: DemoMorningClock(time: now), userDefaults: store)
        await engine.evaluateThresholds(for: input)
    }

    /// Uses the real nudge engine and action handler, with only demo quota data.
    private static func showLastCallProof() async {
        let now = Date()
        let suite = "tokei-demo-last-call-\(ProcessInfo.processInfo.processIdentifier)"
        guard let store = UserDefaults(suiteName: suite) else { return }
        defer { store.removePersistentDomain(forName: suite) }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            FileHandle.standardError.write(Data("FACTORY-BLOCKER notification-permission last-call\n".utf8))
            return
        }
        let window = ExpiringHeadroom(providerID: .codex, providerName: "Codex", accountID: nil,
                                      windowType: .weekly, bucketKey: "demo-weekly", usedPercent: 55,
                                      resetAt: now.addingTimeInterval(5 * 3600), observedAt: now,
                                      confidence: .providerReported)
        let empty = BurnSnapshot.empty(now: now)
        let burn = BurnSnapshot(generatedAt: now, today: empty.today, streak: empty.streak, expiring: [window],
                                records: empty.records, leaderboard: [], badges: [], recentWindows: [],
                                tier: nil, monthValueMultiple: nil, moments: [])
        let provider = ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
                                        todayUsage: .unavailable, weekUsage: .unavailable)
        let engine = NotificationEngine(clock: DemoMorningClock(time: now), userDefaults: store)
        await engine.evaluateBurn(burn, providers: [provider])
    }

    private static func summarySnapshots(_ snapshots: [ProviderSnapshot], now: Date) -> [ProviderSnapshot] {
        snapshots.map { snapshot in
            let windows = snapshot.quotaWindows.filter { $0.type == .weekly }.map { window in
                QuotaWindow(providerID: snapshot.providerID, type: window.type, used: 81, limit: 100,
                            resetAt: window.resetAt, confidence: .providerReported, source: "demo",
                            bucketKey: window.bucketKey, observedAt: now)
            }
            return ProviderSnapshot(providerID: snapshot.providerID, displayName: snapshot.displayName,
                                    authStatus: snapshot.authStatus, quotaWindows: windows,
                                    todayUsage: snapshot.todayUsage, weekUsage: snapshot.weekUsage)
        }
    }

    private static func outcomeSnapshots(now: Date, reset: Date, used: Double) -> [ProviderSnapshot] {
        let providers: [ProviderID] = [.codex, .claudeCode]
        return providers.map { provider in
            let name = provider == .codex ? "Codex" : "Claude Code"
            let window = QuotaWindow(providerID: provider, type: .weekly,
                                     used: provider == .codex ? used : 40, limit: 100, resetAt: reset,
                                     confidence: .providerReported, source: "demo", observedAt: now)
            return ProviderSnapshot(providerID: provider, displayName: name, authStatus: .authenticated,
                                    quotaWindows: [window], todayUsage: .unavailable, weekUsage: .unavailable)
        }
    }

    private static func showUnreadableMorningProof(now: Date, store: UserDefaults) async {
        let offline = UserDefaults.standard.bool(forKey: "TokeiProofMorningOffline")
        let center = DemoUnreadableCenter()
        let snapshot = ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
                                        todayUsage: .unavailable, weekUsage: .unavailable)
        let sample = QuotaSample(providerID: .codex, windowType: .weekly, bucketKey: "codex_weekly",
                                 usedPercent: 40, used: 40, limit: 100, sampledAt: now.addingTimeInterval(-86_400))
        let engine = NotificationEngine(notificationCenter: center, clock: DemoMorningClock(time: now),
                                        userDefaults: store)
        await engine.evaluateThresholds(for: [snapshot], samples: [sample], refreshWasOnline: !offline)
        let sent = await center.count
        if offline && sent == 0 {
            FileHandle.standardError.write(Data("MORNING-PROOF-OFFLINE no warning\n".utf8))
        }
    }

}
#endif
