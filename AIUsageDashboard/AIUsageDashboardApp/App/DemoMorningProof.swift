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
        if UserDefaults.standard.bool(forKey: "TokeiProofAfternoon") {
            await showAfternoonProof()
        } else if UserDefaults.standard.bool(forKey: "TokeiProofLastCall") {
            await showLastCallProof()
        } else {
            await showMorningProof(samples: samples)
        }
    }

    private static func showAfternoonProof() async {
        let calendar = Calendar.current
        guard let now = calendar.date(bySettingHour: 16, minute: 0, second: 0, of: Date()) else { return }
        let morning = now.addingTimeInterval(-6 * 3600)
        let reset = now.addingTimeInterval(9 * 3600)
        let suite = "tokei-demo-afternoon-\(ProcessInfo.processInfo.processIdentifier)"
        guard let store = UserDefaults(suiteName: suite) else { return }
        defer { store.removePersistentDomain(forName: suite) }
        installDefaults(into: store)
        let old = Array(outcomeSnapshots(now: morning, reset: reset, used: 38).prefix(1))
        let seed = NotificationEngine(notificationCenter: DemoUnreadableCenter(),
                                      clock: DemoMorningClock(time: morning),
                                      userDefaults: store)
        await seed.evaluateMorning(for: old, calendar: calendar)
        let morningState = store.data(forKey: "burnNotificationState")
        let input = Array(outcomeSnapshots(now: now, reset: reset, used: 38).prefix(1))
        let preview = NotificationEngine(notificationCenter: DemoUnreadableCenter(), clock: DemoMorningClock(time: now),
                                         userDefaults: store)
        await preview.evaluateMorning(for: input, calendar: calendar)
        store.removeObject(forKey: "afternoonReminderDay")
        store.set(morningState, forKey: "burnNotificationState")
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            FileHandle.standardError.write(Data("FACTORY-BLOCKER notification-permission afternoon-reminder\n".utf8))
            return
        }
        let engine = NotificationEngine(clock: DemoMorningClock(time: now), userDefaults: store)
        await engine.evaluateMorning(for: input, calendar: calendar)
    }

    private static func showMorningProof(samples: [QuotaSample]) async {
        guard UserDefaults.standard.bool(forKey: "TokeiProofMorning") else { return }
        let calendar = Calendar.current
        let morning = max(Date(), calendar.date(bySettingHour: 8, minute: 30, second: 0, of: Date()) ?? Date())
        let capacitySamples = DashboardViewModel.demoCapacitySamples(samples)
        let unreadable = UserDefaults.standard.bool(forKey: "TokeiProofMorningUnreadable")
        let demoSnapshots = snapshots(now: morning)
        var input = UserDefaults.standard.bool(forKey: "TokeiProofMorningWeekly") ? demoSnapshots.map { snapshot in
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
        let samples = morningPickSamples(capacitySamples, morning: morning, store: store)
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
        await previewMorning(snapshots: input, samples: samples, morning: morning, store: store, suite: suite)
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            FileHandle.standardError.write(Data("FACTORY-BLOCKER notification-permission morning-briefing\n".utf8))
            return
        }
        let engine = NotificationEngine(clock: DemoMorningClock(time: morning), userDefaults: store)
        await engine.evaluateMorning(for: input, calendar: calendar, samples: samples)
    }
    private static func previewMorning(snapshots: [ProviderSnapshot], samples: [QuotaSample], morning: Date,
                                       store: UserDefaults, suite: String) async {
        // Preview the real engine without consuming the actual demo delivery's history or daily cap.
        let previewSuite = suite + "-preview"
        guard let previewStore = UserDefaults(suiteName: previewSuite) else { return }
        defer { previewStore.removePersistentDomain(forName: previewSuite) }
        previewStore.setPersistentDomain(store.persistentDomain(forName: suite) ?? [:], forName: previewSuite)
        previewStore.setVolatileDomain(store.volatileDomain(forName: UserDefaults.argumentDomain),
                                       forName: UserDefaults.argumentDomain)
        let preview = NotificationEngine(notificationCenter: DemoUnreadableCenter(),
            clock: DemoMorningClock(time: morning), userDefaults: previewStore)
        await preview.evaluateMorning(for: snapshots, calendar: .current, samples: samples)
    }

    private static func morningPickSamples(_ samples: [QuotaSample], morning: Date,
                                           store: UserDefaults) -> [QuotaSample] {
        var samples = samples
        if UserDefaults.standard.bool(forKey: "TokeiProofMorningPicks") {
            for day in (1...5).reversed() {
                let time = morning.addingTimeInterval(-Double(day) * 86_400)
                let reset = time.addingTimeInterval(3600)
                let old = outcomeSnapshots(now: time, reset: reset, used: 38)
                MorningBriefing.make(snapshots: old, now: time)?.recordDelivery(at: time, snapshots: old, in: store)
                samples.append(QuotaSample(providerID: .codex, windowType: .weekly, bucketKey: "codex_weekly",
                    usedPercent: day == 5 ? 38 : 50, used: day == 5 ? 38 : 50, limit: 100,
                    resetAt: reset, sampledAt: time.addingTimeInterval(60)))
            }
        }
        return samples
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
