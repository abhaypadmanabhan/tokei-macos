import AIUsageDashboardCore

/// Connected agents must be detected locally or added by the person. Snapshot
/// availability comes from the provider: even an absent provider returns a snapshot.
enum ConnectionsList {
    static func agents(
        snapshots: [ProviderSnapshot],
        isAdded: (ProviderID) -> Bool
    ) -> [ProviderID] {
        let providers = Set(snapshots.filter {
            $0.availability == .installed || isAdded($0.providerID)
        }.map(\.providerID))
        return ProviderID.allCases.filter { providers.contains($0) }
    }
}
