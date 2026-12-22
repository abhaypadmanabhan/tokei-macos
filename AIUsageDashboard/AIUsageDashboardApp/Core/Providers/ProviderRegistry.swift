import Foundation

public actor ProviderRegistry {
    public let providers: [any UsageProvider]

    public init(providers: [any UsageProvider]) {
        self.providers = providers
    }

    public static func `default`() -> ProviderRegistry {
        let grokBilling = GrokBillingClientImpl(refresher: CLIGrokLoginRefresher())
        return ProviderRegistry(providers: [
            // Every Claude account on this machine, not just `~/.claude` — see `ClaudeAccount`.
            ClaudeCodeProvider(accounts: []),
            CodexProvider(liveQuotaClient: CodexRateLimitClient()),
            CursorProvider(grokBillingClient: grokBilling),
            ClineProvider(),
            AntigravityProvider(),
            OpencodeProvider(),
            GeminiProvider(),
            CopilotProvider(),
            GrokProvider(client: grokBilling)
        ])
    }

    public func snapshotAll() async -> [ProviderSnapshot] {
        await snapshots(for: nil)
    }

    func snapshots(for providerIDs: Set<ProviderID>?, userInitiated: Bool = false) async -> [ProviderSnapshot] {
        await withTaskGroup(of: ProviderSnapshot.self) { group in
            for provider in providers where providerIDs?.contains(provider.id) ?? true {
                group.addTask {
                    if userInitiated, let aware = provider as? UserRefreshAwareProvider {
                        await aware.prepareForUserRefresh()
                    }
                    PerformanceProbe.emit("provider_refresh", fields: ["provider": provider.id.rawValue])
                    let availability = await provider.detectAvailability()
                    do {
                        var snapshot = try await provider.fetchSnapshot()
                        snapshot.availability = availability
                        return snapshot
                    } catch {
                        return ProviderSnapshot(
                            providerID: provider.id,
                            displayName: provider.displayName,
                            authStatus: .error,
                            todayUsage: .unavailable,
                            weekUsage: .unavailable,
                            warnings: [ProviderWarning(
                                message: "Could not refresh \(provider.displayName).",
                                level: .error
                            )],
                            availability: availability
                        )
                    }
                }
            }
            var snapshots: [ProviderSnapshot] = []
            for await snapshot in group {
                snapshots.append(snapshot)
            }
            return snapshots
        }
    }
}
