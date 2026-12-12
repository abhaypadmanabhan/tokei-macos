import AIUsageDashboardCore

/// Connected agents must be detected locally or added by the person. Snapshot
/// presence alone is not detection: even an absent provider returns a snapshot.
enum ConnectionsList {
    static func agents(
        snapshots: [ProviderSnapshot],
        isInstalled: (ProviderID) -> Bool,
        isAdded: (ProviderID) -> Bool
    ) -> [ProviderID] {
        let providers = Set(snapshots.map(\.providerID))
        return ProviderID.allCases.filter { providers.contains($0) && (isInstalled($0) || isAdded($0)) }
    }
}
