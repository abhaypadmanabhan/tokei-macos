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
        guard isActive, UserDefaults.standard.bool(forKey: "TokeiProofMorning") else { return }
        let calendar = Calendar.current
        let morning = max(Date(), calendar.date(bySettingHour: 8, minute: 30, second: 0, of: Date()) ?? Date())
        let samples = DashboardViewModel.demoCapacitySamples(samples)
        let unreadable = UserDefaults.standard.bool(forKey: "TokeiProofMorningUnreadable")
        let weeklyOnly = UserDefaults.standard.bool(forKey: "TokeiProofMorningWeekly")
        let demoSnapshots = snapshots(now: morning)
        let input = weeklyOnly ? demoSnapshots.map { snapshot in
            ProviderSnapshot(providerID: snapshot.providerID, displayName: snapshot.displayName,
                             authStatus: snapshot.authStatus,
                             quotaWindows: snapshot.quotaWindows.filter { $0.type == .weekly },
                             todayUsage: snapshot.todayUsage, weekUsage: snapshot.weekUsage)
        } : demoSnapshots
        let suite = "tokei-demo-morning-\(ProcessInfo.processInfo.processIdentifier)"
        guard let store = UserDefaults(suiteName: suite) else { return }
        defer { store.removePersistentDomain(forName: suite) }
        store.setVolatileDomain(defaults, forName: UserDefaults.argumentDomain)
        if unreadable {
            await showUnreadableMorningProof(now: morning, store: store)
            return
        }
        guard let briefing = MorningBriefing.make(snapshots: input, now: morning, calendar: calendar,
                                                  planCosts: MaxxerPlanCostStore(defaults: store)) else { return }
        FileHandle.standardError.write(Data(("MORNING-PROOF " + briefing.body +
            (OverviewCapacity(snapshots: input, samples: samples, now: morning).briefingSentence.map { " " + $0 } ?? "")
            + "\n").utf8))
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            FileHandle.standardError.write(Data("FACTORY-BLOCKER notification-permission morning-briefing\n".utf8))
            return
        }
        let engine = NotificationEngine(clock: DemoMorningClock(time: morning), userDefaults: store)
        await engine.evaluateMorning(for: input, calendar: calendar, samples: samples)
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
