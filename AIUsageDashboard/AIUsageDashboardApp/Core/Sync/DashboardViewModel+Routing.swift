import Foundation

extension DashboardViewModel {
    public func setSuggestInRouting(_ enabled: Bool, for provider: ProviderID) {
        var permanent = RoutingPreferences.permanentExcludedProviders(in: burnDefaults)
        if enabled { permanent.remove(provider) } else { permanent.insert(provider) }
        RoutingPreferences.save(permanent, in: burnDefaults)
        routingPreferencesChanged()
    }

    public func skipRoutingToday(for provider: ProviderID) {
        RoutingPreferences.skipToday(provider, in: burnDefaults, now: now(), calendar: analyticsCalendar)
        routingPreferencesChanged()
    }

    public func undoRoutingSkip(for provider: ProviderID) {
        RoutingPreferences.undoSkip(provider, in: burnDefaults)
        routingPreferencesChanged()
    }

    /// Called on every saved/live refresh so midnight expiry needs no restart.
    func reloadRoutingPreferences() {
        let permanent = RoutingPreferences.permanentExcludedProviders(in: burnDefaults)
        let skipped = RoutingPreferences.skippedProviders(in: burnDefaults, now: now())
        if routingPermanentExcludedProviders != permanent { routingPermanentExcludedProviders = permanent }
        if routingSkippedProviders != skipped { routingSkippedProviders = skipped }
        let effective = permanent.union(skipped)
        if routingExcludedProviders != effective { routingExcludedProviders = effective }
    }

    private func routingPreferencesChanged() {
        reloadRoutingPreferences()
        Task {
            await syncEngine.publishRoutingPreferences()
            await recomputeBurn(saved: true)
        }
    }
}
