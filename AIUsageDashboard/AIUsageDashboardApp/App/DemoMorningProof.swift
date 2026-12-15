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
    static func showMorningProofIfRequested() async {
        guard isActive, UserDefaults.standard.bool(forKey: "TokeiProofMorning") else { return }
        let calendar = Calendar.current
        let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: Date()) ?? Date()
        let input = snapshots(now: morning)
        guard let briefing = MorningBriefing.make(snapshots: input, now: morning, calendar: calendar) else { return }
        FileHandle.standardError.write(Data(("MORNING-PROOF " + briefing.body + "\n").utf8))
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            FileHandle.standardError.write(Data("FACTORY-BLOCKER notification-permission morning-briefing\n".utf8))
            return
        }
        let suite = "tokei-demo-morning-\(ProcessInfo.processInfo.processIdentifier)"
        guard let store = UserDefaults(suiteName: suite) else { return }
        let engine = NotificationEngine(clock: DemoMorningClock(time: morning), userDefaults: store)
        await engine.evaluateMorning(for: input, calendar: calendar)
    }
}
#endif
