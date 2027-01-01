import Foundation
import UserNotifications

/// Injectable source of "now" so threshold logic can be tested deterministically.
public protocol Clock: Sendable {
    func now() -> Date
}

public struct SystemClock: Clock {
    public init() {}
    public func now() -> Date { Date() }
}

// MARK: - Notification Engine

public actor NotificationEngine {
    public static let shared = NotificationEngine()

    public static let notificationThresholds: [Int] = ThresholdEvaluator.thresholds
    public static let notificationsEnabledKey = "notificationsEnabled"
    private static let firedKeysDefaultsKey = "notificationThresholdFiredKeys"
    private static let predictiveKeysDefaultsKey = "predictiveQuotaWarningFiredKeys"

    private let notificationCenter: UserNotificationCenter
    private let clock: Clock
    private let helperIsCurrent: @Sendable () -> Bool
    private let userDefaults: UserDefaults
    private var firedKeys: Set<FiredNotificationKey>
    private var predictiveKeys: Set<PredictiveQuotaWarning.Key>
    private var isEvaluating = false
    private static let burnStateKey = "burnNotificationState"
    private var burnState: BurnNudgeState
    private var isEvaluatingBurn = false

    public init(
        notificationCenter: UserNotificationCenter = UserNotificationCenterWrapper(),
        clock: Clock = SystemClock(),
        userDefaults: UserDefaults = .standard,
        helperIsCurrent: @escaping @Sendable () -> Bool = { RouteCopy.installedHelperIsCurrent() }
    ) {
        MorningBriefing.migratePreferences(in: userDefaults)
        self.notificationCenter = notificationCenter
        self.clock = clock
        self.helperIsCurrent = helperIsCurrent
        self.userDefaults = userDefaults
        self.firedKeys = Self.loadFiredKeys(from: userDefaults)
        self.burnState = userDefaults.data(forKey: Self.burnStateKey).flatMap {
            try? JSONDecoder().decode(BurnNudgeState.self, from: $0)
        } ?? BurnNudgeState()
        self.predictiveKeys = userDefaults.data(forKey: Self.predictiveKeysDefaultsKey).flatMap {
            try? JSONDecoder().decode(Set<PredictiveQuotaWarning.Key>.self, from: $0)
        } ?? []
    }

    public func evaluateThresholds(
        for snapshots: [ProviderSnapshot], samples: [QuotaSample] = [], refreshWasOnline: Bool = true
    ) async {
        // Offline attempts cannot establish that sign-ins need attention. Normal briefings
        // and quota warnings still evaluate the available readings as before.
        await evaluateMorning(for: snapshots, samples: samples, refreshCompleted: refreshWasOnline)
        let enabled = userDefaults.object(forKey: Self.notificationsEnabledKey) as? Bool ?? true
        guard enabled, !isEvaluating else { return }
        isEvaluating = true
        defer { isEvaluating = false }

        let thresholds = Dictionary(snapshots.map {
            ($0.providerID, Self.thresholds(for: $0.providerID, defaults: userDefaults))
        }, uniquingKeysWith: { first, _ in first })

        let result = ThresholdEvaluator.evaluate(
            snapshots: snapshots,
            clock: clock,
            previouslyFired: firedKeys,
            thresholdsByProvider: thresholds
        )
        let now = clock.now()
        predictiveKeys = predictiveKeys.filter {
            $0.resetAt.addingTimeInterval(PredictiveQuotaWarning.Key.resetTolerance) > now
        }
        let predictiveEnabled = userDefaults.object(forKey: "predictiveQuotaWarningsEnabled") as? Bool ?? true
        let predictions = predictiveEnabled ? PredictiveQuotaWarning.evaluate(snapshots: snapshots, now: now)
            .filter { !hasFiredPrediction($0.key, at: now) } : []

        guard !result.notifications.isEmpty || !predictions.isEmpty else {
            firedKeys = result.fired
            Self.saveFiredKeys(firedKeys, to: userDefaults)
            return
        }

        // Lazy authorization: only ask the user when we actually have something to say.
        do {
            let granted = try await notificationCenter.requestAuthorization(options: [.alert, .sound])
            guard granted else { return }
        } catch {
            return
        }

        firedKeys = result.fired
        await deliver(thresholds: result.notifications, predictions: predictions, snapshots: snapshots)
    }

    /// Shares the burn delivery lock so a refresh cannot race a reset-time nudge.
    public func evaluateMorning(
        for snapshots: [ProviderSnapshot], calendar: Calendar = .current, samples: [QuotaSample] = [],
        refreshCompleted: Bool = false
    ) async {
        guard !isEvaluatingBurn else { return }
        isEvaluatingBurn = true
        defer { isEvaluatingBurn = false }
        await evaluateUnreadableMorning(snapshots, samples: samples, calendar: calendar,
                                        refreshCompleted: refreshCompleted)
        guard morningCandidate(snapshots, now: clock.now(), calendar: calendar) != nil
                || morningSummary(snapshots, samples: samples, now: clock.now(), calendar: calendar) != nil
        else { return }
        do {
            guard try await notificationCenter.requestAuthorization(options: [.alert, .sound]) else { return }
        } catch { return }
        let now = clock.now()
        let briefing = morningCandidate(snapshots, now: now, calendar: calendar)
        let summary = morningSummary(snapshots, samples: samples, now: now, calendar: calendar)
        guard briefing != nil || summary != nil else { return }
        let target = briefing == nil ? nil : RoutePlan.make(snapshots: snapshots, now: now,
                                    excludedProviders: MorningBriefing.deliveryExclusions(
                                        snapshots, defaults: userDefaults))
            .recommendation?.providerID
        let command = target.flatMap { provider in
            snapshots.first { $0.providerID == provider && $0.availability == .installed }
                .flatMap { RouteCopy.copyCommand(for: $0.providerID, snapshots: snapshots, now: now,
                                                 helperIsCurrent: helperIsCurrent()) }
        }
        let body = briefing?.deliveryBody(snapshots: snapshots, samples: samples, now: now,
                                          defaults: userDefaults, summary: summary) ?? summary ?? ""
        let request = NotificationRequest(identifier: "morning_" + (briefing?.window.id ?? "capacity_summary"),
                                          title: "Tokei", body: body, sound: false, command: command)
        do {
            try await notificationCenter.add(request: request)
            briefing?.recordDelivery(at: clock.now(), snapshots: snapshots, in: userDefaults)
            if summary != nil { userDefaults.set(now, forKey: "morningCapacitySummaryDeliveredAt") }
            burnState.morningDay = calendar.startOfDay(for: now)
            if let briefing { burnState.dailyWindows.update(with: briefing.window.burnNudgeKey) }
            saveBurnState()
        } catch { return }
    }

    private func evaluateUnreadableMorning(
        _ snapshots: [ProviderSnapshot], samples: [QuotaSample], calendar: Calendar, refreshCompleted: Bool
    ) async {
        let now = clock.now()
        let eligible = UnreadableMorning.eligible(snapshots, defaults: userDefaults)
        let deliveredKey = "morningUnreadableDelivered"
        if UnreadableMorning.hasReadablePlan(eligible, now: now) {
            userDefaults.removeObject(forKey: deliveredKey)
            return
        }
        guard refreshCompleted,
              !userDefaults.bool(forKey: deliveredKey),
              userDefaults.object(forKey: Self.notificationsEnabledKey) as? Bool ?? true,
              userDefaults.object(forKey: MorningBriefing.enabledKey) as? Bool ?? true,
              let hour = calendar.date(bySettingHour: MorningBriefing.hour(in: userDefaults), minute: 0,
                                       second: 0, of: now), now >= hour.addingTimeInterval(30 * 60),
              UnreadableMorning.hasRecentPlan(eligible, samples: samples, now: now) else { return }
        do {
            guard try await notificationCenter.requestAuthorization(options: [.alert, .sound]) else { return }
            try await notificationCenter.add(request: NotificationRequest(
                identifier: "morning_unreadable", title: "Tokei", body: UnreadableMorning.body, sound: false))
            userDefaults.set(true, forKey: deliveredKey)
            userDefaults.removeObject(forKey: MorningPickOutcome.defaultsKey)
        } catch { return }
    }

    private func morningCandidate(
        _ snapshots: [ProviderSnapshot], now: Date, calendar: Calendar
    ) -> MorningBriefing? {
        guard morningDeliveryAllowed(now: now, calendar: calendar),
              let briefing = MorningBriefing.make(snapshots: snapshots, now: now, calendar: calendar,
                                                  planCosts: MaxxerPlanCostStore(defaults: userDefaults),
                                                  excludedProviders: MorningBriefing.deliveryExclusions(
                                                    snapshots, defaults: userDefaults)),
              !burnState.dailyWindows.contains(where: { $0.suppresses(briefing.window.burnNudgeKey, now: now) })
        else { return nil }
        return briefing
    }

    /// Quiet burn notifications share one persisted cap per local day. Failed or denied
    /// deliveries never consume that cap or suppress a later successful attempt.
    public func evaluateBurn(_ snapshot: BurnSnapshot, calendar: Calendar = .current,
                             providers: [ProviderSnapshot] = []) async {
        guard burnNotificationsEnabled, !isEvaluatingBurn else { return }
        isEvaluatingBurn = true
        defer { isEvaluatingBurn = false }
        let now = clock.now()
        burnState.advance(to: now, calendar: calendar)
        guard burnState.count < BurnNudgePolicy.maxPerDay,
              !BurnNudge.candidates(snapshot: snapshot, delivered: burnState.delivered,
                                   windowKeys: burnState.windows.union(burnState.dailyWindows), now: now).isEmpty
        else { return }
        do {
            guard try await notificationCenter.requestAuthorization(options: [.alert, .sound]) else { return }
        } catch { return }
        let deliveryTime = clock.now()
        burnState.advance(to: deliveryTime, calendar: calendar)
        let candidates = BurnNudge.candidates(
            snapshot: snapshot, delivered: burnState.delivered,
            windowKeys: burnState.windows.union(burnState.dailyWindows), now: deliveryTime
        )
        for candidate in candidates {
            guard burnNotificationsEnabled, burnState.count < BurnNudgePolicy.maxPerDay else { break }
            let provider = candidate.windowKey.flatMap { key in providers.first { $0.providerID == key.providerID } }
            let (command, accountNote) = burnCommand(provider, candidate: candidate, now: deliveryTime)
            let request = NotificationRequest(identifier: "burn_" + candidate.key, title: "Tokei",
                                              body: candidate.body + accountNote, sound: false, command: command)
            do {
                try await notificationCenter.add(request: request)
                burnState.count += 1
                burnState.delivered[candidate.key] = deliveryTime
                if let key = candidate.windowKey {
                    burnState.windows.update(with: key)
                    burnState.dailyWindows.update(with: key)
                }
                saveBurnState()
            } catch { continue }
        }
    }

    private var burnNotificationsEnabled: Bool {
        (userDefaults.object(forKey: Self.notificationsEnabledKey) as? Bool ?? true) &&
            (userDefaults.object(forKey: BurnNudgePolicy.enabledKey) as? Bool ?? true)
    }

    private func hasFiredPrediction(_ key: PredictiveQuotaWarning.Key, at now: Date) -> Bool {
        predictiveKeys.contains { $0.suppresses(key, now: now) }
    }

    private nonisolated static func thresholds(for provider: ProviderID, defaults: UserDefaults) -> [Int] {
        guard let values = defaults.object(forKey: "notificationThresholds.\(provider.rawValue)") as? [Int],
              values.count <= 4, values.allSatisfy({ (1...100).contains($0) }) else { return notificationThresholds }
        return Set(values).sorted()
    }

    private nonisolated static func body(for evaluation: ThresholdEvaluation) -> String {
        let resetString: String
        if let resetAt = evaluation.resetAt {
            let formatter = DateFormatter()
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            resetString = formatter.string(from: resetAt)
        } else {
            resetString = "unknown"
        }
        return "\(evaluation.displayName) \(evaluation.windowType.rawValue) window at " +
            "\(Int(min(100, max(0, evaluation.percent))))% — resets \(resetString)"
    }

    private nonisolated static func loadFiredKeys(from defaults: UserDefaults) -> Set<FiredNotificationKey> {
        guard let data = defaults.data(forKey: firedKeysDefaultsKey),
              let decoded = try? JSONDecoder().decode(Set<FiredNotificationKey>.self, from: data) else {
            return []
        }
        return decoded
    }

    private nonisolated static func saveFiredKeys(_ keys: Set<FiredNotificationKey>, to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(keys) {
            defaults.set(data, forKey: firedKeysDefaultsKey)
        }
    }
}

extension NotificationEngine {
    private func deliver(thresholds: [ThresholdEvaluation], predictions: [PredictiveQuotaWarning],
                         snapshots: [ProviderSnapshot]) async {
        for evaluation in thresholds {
            let alternative = evaluation.threshold == 100
                ? warningAlternative(for: evaluation.providerID, snapshots: snapshots) : nil
            let identifier = evaluation.threshold == 100 ? "quota_limit|\(UUID().uuidString)"
                : "\(evaluation.providerID.rawValue)_\(evaluation.threshold)_\(UUID().uuidString)"
            let request = NotificationRequest(
                identifier: identifier,
                title: "Tokei",
                body: Self.body(for: evaluation) + (alternative.map { ". " + $0.sentence } ?? ""),
                sound: true, command: alternative?.command
            )
            do { try await notificationCenter.add(request: request) } catch { firedKeys.remove(evaluation.key) }
        }
        for prediction in predictions {
            guard !hasFiredPrediction(prediction.key, at: clock.now()) else { continue }
            let alternative = warningAlternative(for: prediction.key.providerID, snapshots: snapshots)
            let request = NotificationRequest(
                identifier: "quota_prediction|\(UUID().uuidString)", title: "Tokei",
                body: prediction.body + (alternative.map { " " + $0.sentence } ?? ""),
                sound: true, command: alternative?.command
            )
            do {
                try await notificationCenter.add(request: request)
                predictiveKeys.update(with: prediction.key)
            } catch { continue }
        }
        Self.saveFiredKeys(firedKeys, to: userDefaults)
        if let data = try? JSONEncoder().encode(predictiveKeys) {
            userDefaults.set(data, forKey: Self.predictiveKeysDefaultsKey)
        }
    }

    /// Preserve RoutePlan's ordering while removing the account under pressure and
    /// every row that draws on its shared pool. Positional IDs retain account identity.
    private func warningAlternative(
        for provider: ProviderID, snapshots: [ProviderSnapshot]
    ) -> (sentence: String, command: String?)? {
        let now = clock.now()
        guard let source = snapshots.first(where: { $0.providerID == provider }) else { return nil }
        let limits = RoutePlan.bindingWindows(in: source.quotaWindows, providerID: provider)
        guard RoutePlan.hasTrustedCoverage(windows: limits, providerID: provider, now: now,
                                           requiresObservationTime: true) else { return nil }
        let pools = Set(limits.filter(SharedQuotaPool.isShared).compactMap(\.bucketKey))
        let sourceIndex = source.accounts?.firstIndex { $0.id == source.headlineAccountID }
        let plan = RoutePlan.make(snapshots: snapshots, now: now,
                                  excludedProviders: MorningBriefing.deliveryExclusions(
                                    snapshots, defaults: userDefaults))
        let target = plan.rows.first { row in
            guard row.disposition == .ready,
                  let snapshot = snapshots.first(where: { $0.providerID == row.providerID }) else { return false }
            let accounts = snapshot.accounts ?? []
            let ordinal = Int(row.id.split(separator: ":").last ?? "")
            let index = ordinal.map { $0 - 1 }
            if row.providerID == provider {
                guard let sourceIndex, let index, index != sourceIndex, row.accountLabel != nil else { return false }
            }
            let windows = index.flatMap { accounts.indices.contains($0) ? accounts[$0].quotaWindows : nil }
                ?? snapshot.quotaWindows
            return !windows.contains { window in window.bucketKey.map { pools.contains($0) } ?? false }
        }
        guard let target, let snapshot = snapshots.first(where: { $0.providerID == target.providerID })
        else { return nil }
        let accounts = snapshot.accounts ?? []
        let ordinal = Int(target.id.split(separator: ":").last ?? "")
        let account = ordinal.flatMap { accounts.indices.contains($0 - 1) ? accounts[$0 - 1] : nil }
        let command = snapshot.availability == .installed
            ? RouteCopy.copyCommand(for: target.providerID, snapshots: snapshots, now: now,
                                    accountID: account?.accountID ?? account?.id,
                                    helperIsCurrent: helperIsCurrent()) : nil
        let name = target.providerName + (target.accountLabel.map { " (\($0))" } ?? "")
        var sentence = "\(name) is ready: \(Int(target.remainingPercent.rounded()))% unused."
        if command != nil, accounts.count > 1, command?.hasPrefix("tokei start --for ") != true {
            sentence += " Choose the account in the agent; this command does not select it."
        }
        return (sentence, command)
    }

    private func burnCommand(_ provider: ProviderSnapshot?, candidate: BurnNudge, now: Date) -> (String?, String) {
        let command = provider.flatMap {
            $0.availability == .installed ? RouteCopy.copyCommand(
                for: $0.providerID, snapshots: [$0], now: now, accountID: candidate.windowKey?.accountID,
                helperIsCurrent: candidate.windowKey?.accountID != nil && helperIsCurrent()
            ) : nil
        }
        let selectsAccount = command?.hasPrefix("tokei start --for ") == true
        let note = command != nil && !selectsAccount && (provider?.accounts?.count ?? 0) > 1
            ? " Choose the account in the agent; this command does not select it." : ""
        return (command, note)
    }

    private func morningDeliveryAllowed(now: Date, calendar: Calendar) -> Bool {
        burnState.advance(to: now, calendar: calendar)
        return (userDefaults.object(forKey: Self.notificationsEnabledKey) as? Bool ?? true)
            && (userDefaults.object(forKey: MorningBriefing.enabledKey) as? Bool ?? true)
            && calendar.component(.hour, from: now) >= MorningBriefing.hour(in: userDefaults)
            && burnState.morningDay != calendar.startOfDay(for: now)
    }

    private func morningSummary(
        _ snapshots: [ProviderSnapshot], samples: [QuotaSample], now: Date, calendar: Calendar
    ) -> String? {
        guard morningDeliveryAllowed(now: now, calendar: calendar) else { return nil }
        let week = calendar.dateInterval(of: .weekOfYear, for: now)
        let lastSummary = userDefaults.object(forKey: "morningCapacitySummaryDeliveredAt") as? Date
        guard lastSummary.map({ week?.contains($0) != true }) ?? true else { return nil }
        let visible = snapshots.filter { !userDefaults.bool(forKey: "provider_hidden_\($0.providerID.rawValue)") }
        return OverviewCapacity(snapshots: visible, samples: samples, now: now).briefingSentence
    }

    private func saveBurnState() {
        if let data = try? JSONEncoder().encode(burnState) {
            userDefaults.set(data, forKey: Self.burnStateKey)
        }
    }
}
