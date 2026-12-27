#if DEBUG
import Foundation
import UserNotifications
import AIUsageDashboardCore

private struct DemoMorningClock: Clock {
    let time: Date
    func now() -> Date { time }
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
        var input = weeklyOnly ? demoSnapshots.map { snapshot in
            ProviderSnapshot(providerID: snapshot.providerID, displayName: snapshot.displayName,
                             authStatus: snapshot.authStatus,
                             quotaWindows: snapshot.quotaWindows.filter { $0.type == .weekly },
                             todayUsage: snapshot.todayUsage, weekUsage: snapshot.weekUsage)
        } : demoSnapshots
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
        guard let briefing = MorningBriefing.make(snapshots: input, now: morning, calendar: calendar,
                                                  planCosts: MaxxerPlanCostStore(defaults: store)) else { return }
        let summary = outcome == "down" || outcome == "still" ? nil
            : OverviewCapacity(snapshots: input, samples: samples, now: morning).briefingSentence
        let body = briefing.deliveryBody(snapshots: input, samples: samples, now: morning,
                                         defaults: store, summary: summary)
        FileHandle.standardError.write(Data(("MORNING-PROOF " + body + "\n").utf8))
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            FileHandle.standardError.write(Data("FACTORY-BLOCKER notification-permission morning-briefing\n".utf8))
            return
        }
        let engine = NotificationEngine(clock: DemoMorningClock(time: morning), userDefaults: store)
        await engine.evaluateMorning(for: input, calendar: calendar, samples: samples)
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
        FileHandle.standardError.write(Data(("MORNING-PROOF " + UnreadableMorning.body + "\n").utf8))
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            FileHandle.standardError.write(Data("FACTORY-BLOCKER notification-permission unreadable-briefing\n".utf8))
            return
        }
        let snapshot = ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
                                        todayUsage: .unavailable, weekUsage: .unavailable)
        let sample = QuotaSample(providerID: .codex, windowType: .weekly, bucketKey: "codex_weekly",
                                 usedPercent: 40, used: 40, limit: 100, sampledAt: now.addingTimeInterval(-86_400))
        let engine = NotificationEngine(clock: DemoMorningClock(time: now), userDefaults: store)
        await engine.evaluateThresholds(for: [snapshot], samples: [sample])
    }

}
#endif
