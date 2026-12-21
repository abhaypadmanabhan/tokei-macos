import Foundation

extension BurnEngine {
    /// Reset estimates jitter. Keep each account/series separate, then merge nearby reset
    /// readings into one instance before choosing its final pre-reset sample.
    static func windowOutcomes(samples: [QuotaSample], now: Date) -> [BurnWindowOutcome] {
        struct Series: Hashable {
            let provider: ProviderID
            let account: String?
            let type: QuotaWindowType
            let bucket: String
        }
        let accountProviders = Set(samples.filter { $0.accountID != nil }.map(\.providerID))
        var series: [Series: [QuotaSample]] = [:]
        for sample in samples {
            guard ExpiringHeadroomFinder.Policy.standard.horizon(for: sample.windowType) != nil,
                  sample.resetAt != nil, sample.usedPercent.isFinite,
                  sample.accountID != nil || !accountProviders.contains(sample.providerID) else { continue }
            let key = Series(provider: sample.providerID, account: sample.accountID,
                             type: sample.windowType, bucket: sample.bucketKey)
            series[key, default: []].append(sample)
        }
        var outcomes: [BurnWindowOutcome] = []
        for (key, readings) in series {
            for instance in QuotaResetPeriods.group(readings) {
                guard let reset = instance.resetAt, reset <= now,
                      let last = instance.samples.filter({ $0.sampledAt < reset })
                        .max(by: { $0.sampledAt < $1.sampledAt }) else { continue }
                outcomes.append(BurnWindowOutcome(providerID: key.provider, accountID: key.account,
                                                   windowType: key.type, bucketKey: key.bucket, resetAt: reset,
                                                   finalUsedPercent: min(100, max(0, last.usedPercent))))
            }
        }
        return outcomes.sorted { $0.resetAt == $1.resetAt ? $0.id < $1.id : $0.resetAt < $1.resetAt }
    }
}

// Callers isolate provider/account/window/bucket first. Nil resets remain one
// unsegmented period; sorted adjacent estimates use Burn's reset tolerance.
enum QuotaResetPeriods {
    struct Period {
        var resetAt: Date?
        var samples: [QuotaSample]
    }

    static func group(_ samples: [QuotaSample]) -> [Period] {
        let ordered = samples.sorted {
            if $0.resetAt != $1.resetAt { return ($0.resetAt ?? .distantPast) < ($1.resetAt ?? .distantPast) }
            return $0.sampledAt < $1.sampledAt
        }
        var periods: [Period] = []
        for sample in ordered {
            if let last = periods.last,
               (last.resetAt == nil && sample.resetAt == nil)
                || last.resetAt.flatMap({ reset in
                    sample.resetAt.map { $0.timeIntervalSince(reset) <= PredictiveQuotaWarning.Key.resetTolerance }
                }) == true {
                periods[periods.count - 1].resetAt = sample.resetAt
                periods[periods.count - 1].samples.append(sample)
            } else {
                periods.append(Period(resetAt: sample.resetAt, samples: [sample]))
            }
        }
        return periods
    }
}
