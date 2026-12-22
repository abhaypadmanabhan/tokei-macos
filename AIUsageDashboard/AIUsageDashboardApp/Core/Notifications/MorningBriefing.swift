import Foundation

/// The morning planning horizon is wider than the reset-time burn nudge's horizon.
public struct MorningBriefing: Sendable {
    public static let enabledKey = "morningBriefingEnabled"
    public static let hourKey = "morningBriefingHour"
    public static let defaultHour = 8

    /// Preserve the old burn opt-out once; subsequent changes are independent.
    public static func migratePreferences(in defaults: UserDefaults) {
        guard defaults.object(forKey: enabledKey) == nil else { return }
        defaults.set(defaults.object(forKey: BurnNudgePolicy.enabledKey) as? Bool ?? true, forKey: enabledKey)
    }

    public static func hour(in defaults: UserDefaults) -> Int {
        guard let hour = defaults.object(forKey: hourKey) as? Int, (0...23).contains(hour) else {
            return defaultHour
        }
        return hour
    }

    public let window: ExpiringHeadroom
    /// Shared with the popover when the morning notification was missed.
    public let wasteSentence: String
    public let routeAdvice: String
    public var body: String { wasteSentence + " " + routeAdvice }

    /// All surfaces use the same candidates and ordering as the morning notification.
    public static func candidates(
        snapshots: [ProviderSnapshot], now: Date, excludedProviders: Set<ProviderID> = []
    ) -> [ExpiringHeadroom] {
        let policy = ExpiringHeadroomFinder.Policy(minimumUnusedPercent: 40, maximumReadingAge: 30 * 60,
                                                   resetHorizon: 7 * 86_400)
        let eligible = snapshots.filter { !excludedProviders.contains($0.providerID) }
        return ExpiringHeadroomFinder.find(in: eligible, now: now, policy: policy).filter {
            guard let observed = $0.observedAt else { return false }
            let age = now.timeIntervalSince(observed)
            return age >= 0 && age < policy.maximumReadingAge
        }.sorted {
            let leftIsLongPlan = [.weekly, .monthly].contains($0.windowType)
            let rightIsLongPlan = [.weekly, .monthly].contains($1.windowType)
            if leftIsLongPlan != rightIsLongPlan { return leftIsLongPlan }
            if $0.unusedPercent != $1.unusedPercent { return $0.unusedPercent > $1.unusedPercent }
            if $0.resetAt != $1.resetAt { return $0.resetAt < $1.resetAt }
            return $0.id < $1.id
        }
    }

    public static func make(
        snapshots: [ProviderSnapshot], now: Date, calendar: Calendar = .current,
        planCosts: MaxxerPlanCostStore? = nil, excludedProviders: Set<ProviderID> = []
    ) -> Self? {
        guard let window = candidates(snapshots: snapshots, now: now,
                                      excludedProviders: excludedProviders).first else { return nil }
        let route = RoutePlan.make(snapshots: snapshots, now: now, excludedProviders: excludedProviders).recommendation
        let advice: String
        if let route {
            let account = route.accountLabel.map { " (\($0))" } ?? ""
            advice = "Route today's work to \(route.providerName)\(account)."
        } else {
            advice = "Check Route for fresh capacity before sending work."
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEE HH:mm"
        let label = window.windowLabel ?? (window.windowType == .fiveHour ? "5-hour" : window.windowType.rawValue)
        let account = window.accountLabel.map { " (\($0))" } ?? ""
        var value = ""
        if window.windowType == .weekly,
           let monthly = planCosts?.monthlyUSD(for: window.providerID.rawValue) {
            let weekly = monthly * (7.0 / 30)
            let unused = (weekly * (window.unusedPercent / 100)).rounded()
            if unused >= 1 {
                value = " (about $\(String(format: "%.0f", unused)) of " +
                    "$\(String(format: "%.0f", weekly.rounded())) this week)"
            }
        }
        return Self(window: window, wasteSentence: "\(window.providerName)\(account) \(label): " +
                    "\(Int(window.unusedPercent.rounded()))% unused\(value), " +
                    "resets \(formatter.string(from: window.resetAt)).", routeAdvice: advice)
    }
}
