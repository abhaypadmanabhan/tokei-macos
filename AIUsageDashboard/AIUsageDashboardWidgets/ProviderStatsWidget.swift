import SwiftUI
import WidgetKit

struct ProviderStatsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.kind, provider: ProviderTimelineProvider()) { entry in
            ProviderStatsWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Tokei Usage")
        .description("See today’s AI tokens and estimated API cost at a glance.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct ProviderTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> ProviderEntry {
        .example(now: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (ProviderEntry) -> Void) {
        let date = Date()
        let snapshot = WidgetSnapshot.read(from: WidgetSnapshot.cacheURL)
        if context.isPreview && snapshot.usage == nil {
            completion(.example(now: date))
        } else {
            let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            completion(ProviderEntry(date: date, snapshot: snapshot, lowPower: lowPower))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ProviderEntry>) -> Void) {
        let now = Date()
        let snapshot = WidgetSnapshot.read(from: WidgetSnapshot.cacheURL)
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let midnight = Calendar.current.dateInterval(of: .day, for: now)?.end
        let reevaluateAt = now.addingTimeInterval(1800)
        let changes = [snapshot.staleDate(lowPower: lowPower), snapshot.wasteExpiresAt, midnight].compactMap { $0 }
        let dates = [now] + Set(changes).filter { $0 > now && $0 < reevaluateAt }.sorted()
        let entries = dates.map { ProviderEntry(date: $0, snapshot: snapshot, lowPower: lowPower) }
        completion(Timeline(entries: entries, policy: .after(reevaluateAt)))
    }
}

struct ProviderEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let lowPower: Bool

    static func example(now: Date) -> Self {
        let usage = WidgetSnapshot.Usage(
            todayTokens: 12_400_000, todayUSD: 3.68,
            sevenDayTokens: [2_100_000, 9_200_000, 5_400_000, 10_800_000, 8_900_000, 6_100_000, 12_400_000],
            topModel: "claude-sonnet-4-6", isEstimated: false,
            observedAt: now, day: Calendar.current.startOfDay(for: now)
        )
        let snapshot = WidgetSnapshot(usage: usage, issue: nil, showingSavedUsage: false)
        return Self(date: now, snapshot: snapshot, lowPower: false)
    }
}
