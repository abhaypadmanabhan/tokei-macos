import Foundation

/// Routing opt-outs never hide a provider's usage or quota.
public enum RoutingPreferences {
    public static let excludedProvidersKey = "routingExcludedProviderIDs"
    public static let skippedProvidersKey = "routingSkippedProviderUntil"

    public static func permanentExcludedProviders(in defaults: UserDefaults = .standard) -> Set<ProviderID> {
        Set((defaults.stringArray(forKey: excludedProvidersKey) ?? []).compactMap(ProviderID.init(rawValue:)))
    }

    public static func excludedProviders(in defaults: UserDefaults = .standard, now: Date = Date()) -> Set<ProviderID> {
        permanentExcludedProviders(in: defaults).union(skippedProviders(in: defaults, now: now))
    }

    public static func skippedProviders(in defaults: UserDefaults = .standard, now: Date = Date()) -> Set<ProviderID> {
        Set(activeSkips(in: defaults, now: now).keys.compactMap(ProviderID.init(rawValue:)))
    }

    /// The deadline is an instant: changing time zones does not extend an existing skip.
    public static func skipToday(_ provider: ProviderID, in defaults: UserDefaults = .standard,
                                 now: Date = Date(), calendar: Calendar = .current) {
        guard let midnight = calendar.dateInterval(of: .day, for: now)?.end else { return }
        var skips = activeSkips(in: defaults, now: now)
        skips[provider.rawValue] = midnight.timeIntervalSince1970
        saveValue(skips, forKey: skippedProvidersKey, in: defaults)
    }

    public static func undoSkip(_ provider: ProviderID, in defaults: UserDefaults = .standard) {
        var skips = defaults.dictionary(forKey: skippedProvidersKey) ?? [:]
        skips.removeValue(forKey: provider.rawValue)
        saveValue(skips, forKey: skippedProvidersKey, in: defaults)
    }

    /// Only the permanent selection belongs here; callers must not save the effective union.
    public static func save(_ providers: Set<ProviderID>, in defaults: UserDefaults = .standard) {
        saveValue(providers.map(\.rawValue).sorted(), forKey: excludedProvidersKey, in: defaults)
    }

    private static func activeSkips(in defaults: UserDefaults, now: Date) -> [String: Double] {
        var skips: [String: Double] = [:]
        for (key, value) in defaults.dictionary(forKey: skippedProvidersKey) ?? [:] {
            guard ProviderID(rawValue: key) != nil, let end = value as? Double,
                  end.isFinite, end > now.timeIntervalSince1970 else { continue }
            skips[key] = end
        }
        return skips
    }

    private static func saveValue(_ value: Any, forKey key: String, in defaults: UserDefaults) {
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if arguments[key] != nil {
            // Demo/launch overrides stay in memory, including interactive changes.
            arguments[key] = value
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        } else {
            defaults.set(value, forKey: key)
        }
    }
}
