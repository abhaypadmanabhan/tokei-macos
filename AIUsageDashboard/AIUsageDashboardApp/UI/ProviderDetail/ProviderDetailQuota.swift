import Foundation
import AIUsageDashboardCore

struct ProviderDetailQuota {
    let windows: [QuotaWindow]
    let readingConfidence: MetricConfidence
    let familyDisclosure: String?

    init(snapshot: ProviderSnapshot, snapshots: [ProviderSnapshot], now: Date = Date()) {
        var windows = snapshot.quotaWindows.filter { $0.confidence != .unavailable }
        if let alternate = SharedQuotaPool.alternateSuperGrokReading(for: snapshot, in: snapshots, now: now) {
            windows.removeAll { $0.bucketKey == SharedQuotaPool.superGrokBucketKey }
            windows.append(alternate)
        }
        self.windows = windows
        familyDisclosure = [.grok, .cursor].contains(snapshot.providerID)
            ? SharedQuotaPool.disclosure(in: snapshots) : nil
        readingConfidence = windows.first { window in
            (window.resetAt.map { $0 > now } ?? true) && (window.used != nil || window.remaining != nil)
        }?.confidence ?? .unavailable
    }

    var showsEnableOnline: Bool { readingConfidence == .unavailable }

    /// What the plan section offers in place of a reading.
    enum OnlineOffer: Equatable {
        /// Live usage is off: one action into Settings to turn it on.
        case enable
        /// Live usage is already on and nothing has landed: a plain note, no action.
        case waiting
    }

    /// `nil` while a reading shows. A provider with no live switch keeps the Settings action.
    func onlineOffer(for providerID: ProviderID, in defaults: UserDefaults = .standard) -> OnlineOffer? {
        onlineOffer(liveOn: ProviderMetadata.liveUsageEnabled(for: providerID, in: defaults))
    }

    /// Accept the view's observed switch so SwiftUI tracks changes to the offer.
    func onlineOffer(liveOn: Bool?) -> OnlineOffer? {
        guard showsEnableOnline else { return nil }
        return liveOn == true ? .waiting : .enable
    }
}
