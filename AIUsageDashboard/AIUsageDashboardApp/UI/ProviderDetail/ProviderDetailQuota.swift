import Foundation
import AIUsageDashboardCore

struct ProviderDetailQuota {
    let windows: [QuotaWindow]
    let readingConfidence: MetricConfidence

    init(snapshot: ProviderSnapshot, snapshots: [ProviderSnapshot], now: Date = Date()) {
        var windows = snapshot.quotaWindows.filter { $0.confidence != .unavailable }
        if let alternate = SharedQuotaPool.alternateSuperGrokReading(for: snapshot, in: snapshots, now: now) {
            windows.removeAll { $0.bucketKey == SharedQuotaPool.superGrokBucketKey }
            windows.append(alternate)
        }
        self.windows = windows
        readingConfidence = windows.first { window in
            (window.resetAt.map { $0 > now } ?? true) && (window.used != nil || window.remaining != nil)
        }?.confidence ?? .unavailable
    }

    var showsEnableOnline: Bool { readingConfidence == .unavailable }
}
