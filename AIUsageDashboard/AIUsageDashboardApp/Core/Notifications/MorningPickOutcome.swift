import Foundation
import CryptoKit

/// The named window from the last successful delivery, never a speculative recommendation.
struct MorningPickOutcome: Codable, Sendable {
    static let defaultsKey = "morningPickOutcome"
    let providerID: ProviderID
    let accountID: String?
    let windowType: QuotaWindowType
    let bucketKey: String
    let historyBucketKey: String
    let unusedPercent: Int
    let resetAt: Date
    let deliveredAt: Date
    let name: String

    init(window: ExpiringHeadroom, historyBucketKey: String, deliveredAt: Date) {
        providerID = window.providerID
        accountID = window.accountID
        windowType = window.windowType
        bucketKey = window.bucketKey
        self.historyBucketKey = historyBucketKey
        unusedPercent = Int(window.unusedPercent.rounded())
        resetAt = window.resetAt
        self.deliveredAt = deliveredAt
        let account = window.accountLabel.map { " (\($0))" } ?? ""
        let label = window.windowLabel ?? (window.windowType == .fiveHour ? "5-hour" : window.windowType.rawValue)
        name = "\(window.providerName)\(account) \(label)"
    }

    static func load(from defaults: UserDefaults) -> Self? {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    func isSameWindow(as window: ExpiringHeadroom) -> Bool {
        providerID == window.providerID && accountID == window.accountID && windowType == window.windowType
            && bucketKey == window.bucketKey
    }

    func sentence(snapshots: [ProviderSnapshot], samples: [QuotaSample], now: Date,
                  excludedProviders: Set<ProviderID>) -> String? {
        guard (0...48 * 3600).contains(now.timeIntervalSince(deliveredAt)),
              !excludedProviders.contains(providerID),
              let snapshot = snapshots.first(where: { $0.providerID == providerID }) else { return nil }
        if resetAt <= now {
            // Require evidence from this cycle, not a similarly named new window or another account.
            guard let last = samples.filter({
                $0.providerID == providerID && $0.accountID == accountID && $0.windowType == windowType
                    && $0.bucketKey == historyBucketKey
                    && hasSameReset($0.resetAt) && $0.sampledAt <= now && $0.sampledAt < resetAt
                    && $0.usedPercent.isFinite && (0...100).contains($0.usedPercent)
                    && $0.limit.isFinite && $0.limit > 0
            }).max(by: { $0.sampledAt < $1.sampledAt }) else { return nil }
            return "Yesterday's pick, \(name), ended at \(Int((100 - last.usedPercent).rounded()))% unused."
        }
        guard let unused = currentUnused(snapshot: snapshot, now: now) else { return nil }
        let current = Int(unused.rounded())
        if current == unusedPercent { return "\(name) is still \(current)% unused." }
        return "Yesterday's pick, \(name), went from \(unusedPercent)% to \(current)% unused."
    }

    func currentUnused(snapshot: ProviderSnapshot, now: Date) -> Double? {
        let windows: [QuotaWindow]
        if let accounts = snapshot.accounts, !accounts.isEmpty {
            guard accountID != nil, let account = accounts.first(where: {
                $0.accountID == accountID && $0.quotaStatus == .eligible
            }) else { return nil }
            windows = account.quotaWindows
        } else {
            guard accountID == nil else { return nil }
            windows = snapshot.quotaWindows
        }
        guard let window = windows.first(where: {
            $0.type == windowType && ($0.bucketKey ?? $0.type.rawValue) == bucketKey && hasSameReset($0.resetAt)
        }), window.confidence == .providerReported || window.confidence == .exact,
              let observed = window.observedAt, observed >= deliveredAt,
              (0..<1800).contains(now.timeIntervalSince(observed)),
              let used = window.used, used.isFinite, used >= 0,
              let limit = window.limit, limit.isFinite, limit > 0, used <= limit else { return nil }
        return 100 - used / limit * 100
    }

    private func hasSameReset(_ other: Date?) -> Bool {
        Self.sameCycle(resetAt, other)
    }

    static func sameCycle(_ reset: Date, _ other: Date?) -> Bool {
        guard let other else { return false }
        return abs(other.timeIntervalSince(reset)) <= PredictiveQuotaWarning.Key.resetTolerance
    }
}

extension MorningBriefing {
    /// Called only after notification delivery succeeds; the demo uses its own isolated defaults.
    public func recordDelivery(at time: Date, snapshots: [ProviderSnapshot], in defaults: UserDefaults) {
        MorningPickHistory.update(in: defaults, now: time)
        defaults.removeObject(forKey: MorningPickOutcome.defaultsKey)
        guard let snapshot = snapshots.first(where: { $0.providerID == window.providerID }) else { return }
        // Account-owned readings cannot be compared with legacy unowned history without an identity.
        if snapshot.accounts?.isEmpty == false && window.accountID == nil { return }
        let windows = window.accountID.map { identity in
            snapshot.accounts?.first(where: { $0.accountID == identity })?.quotaWindows ?? []
        } ?? snapshot.quotaWindows
        guard let source = windows.first(where: {
            $0.type == window.windowType && ($0.bucketKey ?? $0.type.rawValue) == window.bucketKey
                && $0.resetAt == window.resetAt
        }) else { return }
        // QuotaSample uses QuotaWindow.id; preserve it exactly instead of guessing a bucket alias.
        let pick = MorningPickOutcome(window: window, historyBucketKey: source.id, deliveredAt: time)
        pick.save(to: defaults)
        MorningPickHistory.append(pick, in: defaults)
    }

    /// The weekly summary wins the limited notification space. Repeat picks replace today's waste line.
    public func deliveryBody(snapshots: [ProviderSnapshot], samples: [QuotaSample], now: Date,
                             defaults: UserDefaults, summary: String?) -> String {
        if let summary { return body + " " + summary }
        guard let previous = MorningPickOutcome.load(from: defaults),
              let outcome = previous.sentence(snapshots: snapshots, samples: samples, now: now,
                                              excludedProviders: Self.deliveryExclusions(
                                                snapshots, defaults: defaults, now: now))
        else { return body }
        if previous.isSameWindow(as: window) {
            return [outcome, routeAdvice, additionalWasteSentence].compactMap { $0 }.joined(separator: " ")
        }
        return body + " " + outcome
    }

    static func deliveryExclusions(_ snapshots: [ProviderSnapshot], defaults: UserDefaults,
                                   now: Date = Date()) -> Set<ProviderID> {
        RoutingPreferences.excludedProviders(in: defaults, now: now).union(snapshots.filter {
            defaults.bool(forKey: "provider_hidden_\($0.providerID.rawValue)")
        }.map(\.providerID))
    }
}

/// No display labels or raw account identities are retained in the weekly list.
struct MorningPickHistory: Codable {
    static let defaultsKey = "morningPickHistory"
    static let usedDropPoints = 5
    let providerID: ProviderID
    let identity: Data
    let unusedPercent: Int
    let resetAt: Date
    let deliveredAt: Date
    var lastUnused: Int?
    var lastObserved: Date?

    init(_ pick: MorningPickOutcome) {
        providerID = pick.providerID
        identity = Self.identity(pick.providerID, pick.accountID, pick.windowType, pick.historyBucketKey)
        unusedPercent = pick.unusedPercent
        resetAt = pick.resetAt
        deliveredAt = pick.deliveredAt
    }

    private static func identity(_ provider: ProviderID, _ account: String?, _ type: QuotaWindowType,
                                 _ bucket: String) -> Data {
        let fields: [String?] = [provider.rawValue, account, type.rawValue, bucket]
        return Data(SHA256.hash(data: (try? JSONEncoder().encode(fields)) ?? Data()))
    }

    static func load(_ defaults: UserDefaults) -> [Self] {
        if let data = defaults.data(forKey: defaultsKey) {
            return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
        }
        return MorningPickOutcome.load(from: defaults).map { [Self($0)] } ?? []
    }

    static func save(_ picks: [Self], _ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(picks) { defaults.set(data, forKey: defaultsKey) }
    }

    static func append(_ pick: MorningPickOutcome, in defaults: UserDefaults) {
        var picks = load(defaults)
        if !picks.contains(where: { $0.deliveredAt == pick.deliveredAt }) { picks.append(Self(pick)) }
        save(picks.sorted { $0.deliveredAt < $1.deliveredAt }, defaults)
    }

    static func update(in defaults: UserDefaults, now: Date, samples: [QuotaSample] = []) {
        var picks = load(defaults).filter {
            (0...14 * 86_400).contains(now.timeIntervalSince($0.deliveredAt))
        }.sorted { $0.deliveredAt < $1.deliveredAt }
        for index in picks.indices {
            let next = picks.dropFirst(index + 1).first?.deliveredAt ?? now
            let pick = picks[index]
            let last = samples.filter {
                identity($0.providerID, $0.accountID, $0.windowType, $0.bucketKey) == pick.identity
                    && MorningPickOutcome.sameCycle(pick.resetAt, $0.resetAt)
                    && $0.sampledAt > pick.deliveredAt && $0.sampledAt <= next && $0.sampledAt < pick.resetAt
                    && $0.usedPercent.isFinite && (0...100).contains($0.usedPercent)
                    && $0.limit.isFinite && $0.limit > 0
            }.max { $0.sampledAt < $1.sampledAt }
            if let last, last.sampledAt > (pick.lastObserved ?? .distantPast) {
                picks[index].lastUnused = Int((100 - last.usedPercent).rounded())
                picks[index].lastObserved = last.sampledAt
            }
        }
        save(picks, defaults)
    }

    static func summary(_ capacity: String?, defaults: UserDefaults, now: Date, samples: [QuotaSample],
                        excluded: Set<ProviderID>) -> String? {
        update(in: defaults, now: now, samples: samples)
        guard let capacity else { return nil }
        return [capacity, sentence(in: defaults, now: now, excluded: excluded)].compactMap { $0 }.joined(separator: " ")
    }

    static func sentence(in defaults: UserDefaults, now: Date, excluded: Set<ProviderID>) -> String? {
        let known = load(defaults).filter {
            (0..<7 * 86_400).contains(now.timeIntervalSince($0.deliveredAt))
                && !excluded.contains($0.providerID) && $0.lastUnused != nil
        }
        guard known.count >= 3 else { return nil }
        let used = known.filter { $0.unusedPercent - ($0.lastUnused ?? $0.unusedPercent) >= usedDropPoints }.count
        return "You used \(used) of last week's \(known.count) morning picks."
    }
}
