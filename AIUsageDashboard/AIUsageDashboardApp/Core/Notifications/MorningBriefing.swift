import Foundation

/// The morning planning horizon is wider than the reset-time burn nudge's horizon.
public struct MorningBriefing: Sendable {
    public static let enabledKey = "morningBriefingEnabled"
    public static let daysKey = "morningBriefingDays"
    public enum Days: String, Sendable {
        case everyDay, weekdays
    }

    /// Delivery only: in-app waste advice and reset-time nudges stay available every day.
    public static func deliveryDayAllowed(now: Date, calendar: Calendar, defaults: UserDefaults) -> Bool {
        let days = defaults.string(forKey: daysKey).flatMap(Days.init(rawValue:)) ?? .everyDay
        return days == .everyDay || !calendar.isDateInWeekend(now)
    }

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
    /// Single-plan text shared with the compact widget and popover.
    public let wasteSentence: String
    public let routeAdvice: String
    let additionalWasteSentence: String?
    public var body: String {
        [wasteSentence, routeAdvice, additionalWasteSentence].compactMap { $0 }.joined(separator: " ")
    }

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
        var seen: [ProviderID: Set<String?>] = [:]
        let plans = candidates(snapshots: snapshots, now: now, excludedProviders: excludedProviders).filter {
            seen[$0.providerID, default: []].insert($0.accountID).inserted
        }
        guard let window = plans.first else { return nil }
        let others = plans.dropFirst()
        var additionalWaste: String?
        if !others.isEmpty {
            let names = others.prefix(2).map { plan in
                let account = plan.accountLabel.map { " (\($0))" } ?? ""
                return "\(plan.providerName)\(account) (\(Int(plan.unusedPercent.rounded()))%)"
            }.joined(separator: ", ")
            let remainder = others.count > 2 ? ", and \(others.count - 2) more" : ""
            additionalWaste = "Also going to waste: \(names)\(remainder)."
        }
        let plan = RoutePlan.make(snapshots: snapshots, now: now, excludedProviders: excludedProviders)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEE HH:mm"
        let advice: String
        if let route = plan.recommendation {
            let account = route.accountLabel.map { " (\($0))" } ?? ""
            if let wasted = routeRow(for: window, snapshots: snapshots, plan: plan),
               wasted.id != route.id, wasted.disposition == .avoid {
                let label = wasted.windowLabel
                    ?? (wasted.windowType == .fiveHour ? "5-hour" : wasted.windowType.rawValue)
                let until = wasted.resetAt.map { " until \(formatter.string(from: $0))" } ?? ""
                advice = "Its \(label) window is nearly full\(until), so start with \(route.providerName)\(account)."
            } else {
                advice = "Route today's work to \(route.providerName)\(account)."
            }
        } else {
            advice = "Check Route for fresh capacity before sending work."
        }
        let label = window.windowLabel ?? (window.windowType == .fiveHour ? "5-hour" : window.windowType.rawValue)
        let account = window.accountLabel.map { " (\($0))" } ?? ""
        var value = ""
        if window.windowType == .weekly, let monthly = planCosts?.monthlyUSD(for: window.providerID.rawValue) {
            let weekly = monthly * (7.0 / 30)
            let unused = (weekly * (window.unusedPercent / 100)).rounded()
            if unused >= 1 {
                value = " (about $\(String(format: "%.0f", unused)) of " +
                    "$\(String(format: "%.0f", weekly.rounded())) this week)"
            }
        }
        return Self(window: window, wasteSentence: "\(window.providerName)\(account) \(label): " +
                    "\(Int(window.unusedPercent.rounded()))% unused\(value), " +
                    "resets \(formatter.string(from: window.resetAt)).", routeAdvice: advice,
                    additionalWasteSentence: additionalWaste)
    }

    /// Resolve Route's positional row using the waste candidate's account identity,
    /// never the displayed label (two accounts may have the same label).
    private static func routeRow(
        for window: ExpiringHeadroom, snapshots: [ProviderSnapshot], plan: RoutePlan
    ) -> RoutePlan.Row? {
        guard let snapshot = snapshots.first(where: { $0.providerID == window.providerID }) else { return nil }
        let accounts = snapshot.accounts ?? []
        let id: String
        if accounts.isEmpty {
            id = window.providerID.rawValue
        } else if let identity = window.accountID,
                  let index = accounts.firstIndex(where: { $0.accountID == identity }) {
            id = "\(window.providerID.rawValue):\(index + 1)"
        } else if accounts.count == 1 {
            id = "\(window.providerID.rawValue):1"
        } else {
            // Without identity, an explanation could blame a different account.
            return nil
        }
        return plan.rows.first { $0.id == id }
    }
}
