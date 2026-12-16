import Foundation

/// Routing opt-outs never hide a provider's usage or quota.
public enum RoutingPreferences {
    public static let excludedProvidersKey = "routingExcludedProviderIDs"

    public static func excludedProviders(in defaults: UserDefaults = .standard) -> Set<ProviderID> {
        Set((defaults.stringArray(forKey: excludedProvidersKey) ?? []).compactMap(ProviderID.init(rawValue:)))
    }

    public static func save(_ providers: Set<ProviderID>, in defaults: UserDefaults = .standard) {
        let values = providers.map(\.rawValue).sorted()
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if arguments[excludedProvidersKey] != nil {
            // Demo/launch overrides stay in memory, including interactive changes.
            arguments[excludedProvidersKey] = values
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        } else {
            defaults.set(values, forKey: excludedProvidersKey)
        }
    }
}
