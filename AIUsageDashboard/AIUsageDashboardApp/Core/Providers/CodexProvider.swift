import Foundation

public actor CodexProvider: UsageProvider, LocalLogProvider {
    public static let liveQuotaEnabledKey = "codexLiveQuotaEnabled"
    public static let liveQuotaDefaults = [liveQuotaEnabledKey: true]

    public let id: ProviderID = .codex
    public let displayName: String = "OpenAI Codex"
    public let capabilities: ProviderCapabilities = [.localLog, .tokenUsage, .quota]

    private let fileManager: FileManager
    private let parser: CodexJSONLParser
    private let pricing: PricingService
    private let discoverer: any AccountDiscovering
    private let discoveryContext: DiscoveryContext
    private let now: @Sendable () -> Date
    private let liveQuotaClient: CodexRateLimitClient?
    /// Tokei's own sign-in folder (`CodexSignIn.home`); its login wins for the same account.
    private let signInHome: URL?
    private let userDefaultsReader: ProviderUserDefaultsReader
    private var liveReadings: [String: CodexRateLimitClient.Reading] = [:]
    private var lastProbeAt: [String: Date] = [:]
    /// The sign-in folder's file number: a new sign-in or a sign-out changes it.
    private var signInStamp: Int?
    private var ownedReading: CodexRateLimitClient.Reading?
    private var ownedProbeAt: Date?
    private var identityAttribution = CodexIdentityAttribution()

    private struct AccountCollection {
        var profiles: [CodexIdentityAttribution.Profile] = []
        var aggregates: [CodexJSONLParser.AggregateUsage] = []
        var warnings: [ProviderWarning] = []
    }

    public init(
        fileManager: FileManager = .default,
        parser: CodexJSONLParser = .init(),
        codexDirectory: URL? = nil,
        pricing: PricingService = .shared,
        homeDirectory: URL? = nil,
        registeredDirectories: [URL] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        discoverer: any AccountDiscovering = CodexAccountDiscoverer(),
        now: @escaping @Sendable () -> Date = Date.init,
        liveQuotaClient: CodexRateLimitClient? = nil,
        signInHome: URL? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        self.fileManager = fileManager
        self.parser = parser
        self.pricing = pricing
        self.discoverer = discoverer
        self.now = now
        self.liveQuotaClient = liveQuotaClient
        self.signInHome = signInHome
        self.userDefaultsReader = ProviderUserDefaultsReader(userDefaults)

        let home = homeDirectory ?? codexDirectory?.deletingLastPathComponent()
            ?? fileManager.homeDirectoryForCurrentUser
        let registered = codexDirectory.map { [$0] } ?? registeredDirectories
        let inherited = codexDirectory == nil
            ? environment["CODEX_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            : nil
        self.discoveryContext = DiscoveryContext(
            home: home,
            registeredRoots: registered,
            inheritedRoot: inherited,
            fileManager: fileManager
        )
    }

    public func detectAvailability() async -> ProviderAvailability {
        return ((try? discoverer.discover(context: discoveryContext)) ?? []).isEmpty && !hasSignInHome
            ? .notInstalled
            : .installed
    }

    public func authenticate() async throws -> AuthStatus {
        let accounts = try discoverer.discover(context: discoveryContext)
        let hasAuth = accounts.flatMap(\.profiles).contains { profile in
            fileManager.fileExists(
                atPath: profile.root.appendingPathComponent("auth.json").path
            )
        }
        // Tokei's own sign-in counts only once Codex has answered for it: an empty or expired
        // folder is not a login.
        let signedIn = ownedReading != nil && currentSignInStamp() == signInStamp
        return hasAuth || signedIn ? .authenticated : .unauthenticated
    }

    private var hasSignInHome: Bool {
        signInHome.map { fileManager.fileExists(atPath: $0.path) } ?? false
    }

    public func fetchSnapshot() async throws -> ProviderSnapshot {
        let accounts = try discoverer.discover(context: discoveryContext)
        let fetchedAt = now()
        let collected = try await collect(accounts)
        let logUsages = identityAttribution.attribute(
            accounts: accounts,
            profiles: collected.profiles,
            observedAt: fetchedAt
        )

        let attributedUsages = await enrichQuota(logUsages, accounts: accounts)
        let headline = AccountQuotaDecision.headline(
            among: attributedUsages,
            providerID: id,
            now: fetchedAt
        )
        let lifetime = UsageAggregation.sum(collected.aggregates.map(\.lifetime))
        let dailyModels = UsageAggregation.mergeModels(collected.aggregates.map(\.dailyModelUsage))
        let month = Calendar.current.dateInterval(of: .month, for: fetchedAt)
        let modelUsage = UsageAggregation.sumModels(dailyModels.compactMap { day, models in
            guard let month, day >= month.start, day <= fetchedAt else { return nil }
            return models
        })
        let cost = await costUsage(for: modelUsage)

        return ProviderSnapshot(
            providerID: id,
            displayName: displayName,
            authStatus: try await authenticate(),
            quotaWindows: headline?.account.quotaWindows ?? [],
            todayUsage: UsageAggregation.sum(collected.aggregates.map(\.today)),
            weekUsage: UsageAggregation.sum(collected.aggregates.map(\.week)),
            monthUsage: UsageAggregation.sum(collected.aggregates.map(\.month)),
            lifetimeUsage: lifetime,
            costUsage: cost.usage,
            warnings: collected.warnings + cost.warnings,
            lastSyncedAt: fetchedAt,
            dailyTotals: UsageAggregation.merge(collected.aggregates.map(\.dailyTotals)),
            hourlyTotals: UsageAggregation.merge(collected.aggregates.compactMap(\.hourlyTotals)),
            dailyModelUsage: dailyModels,
            accounts: attributedUsages.isEmpty ? nil : attributedUsages,
            headlineAccountID: headline?.account.id
        )
    }

    private func enrichQuota(
        _ usages: [ProviderAccountUsage],
        accounts: [ProviderAccount]
    ) async -> [ProviderAccountUsage] {
        guard let liveQuotaClient,
              userDefaultsReader.bool(forKey: Self.liveQuotaEnabledKey, defaultValue: true) else { return usages }
        await refreshOwnedReading(liveQuotaClient)
        let currentIDs = Set(accounts.map(\.id))
        liveReadings = liveReadings.filter { currentIDs.contains($0.key) }
        lastProbeAt = lastProbeAt.filter { currentIDs.contains($0.key) }
        for account in accounts {
            // Tokei's own sign-in wins for the same account (applied in `applyLiveReading`).
            if let ownedReading, ownedReading.accountID == account.id { continue }
            guard let profile = account.preferredProfile else { continue }
            let date = now()
            if let previous = lastProbeAt[account.id], date.timeIntervalSince(previous) < 300 { continue }
            // Stamp before suspending, so another refresh cannot spawn for this account.
            lastProbeAt[account.id] = date
            // A failed/mismatched probe never clears the last good reading, and a
            // profile that switched identities during the request cannot borrow it.
            if let reading = try? await liveQuotaClient.fetch(root: profile.root),
               reading.accountID == account.id, Self.hasQuota(reading) {
                liveReadings[account.id] = reading
                lastProbeAt[account.id] = now()
            }
        }
        // A sign-out while a CLI probe above was in flight: the owned reading is for a login
        // that is gone, so it is never published.
        if currentSignInStamp() != signInStamp { ownedReading = nil }
        return usages.map(applyLiveReading) + signedInOnlyUsage(currentIDs: currentIDs)
    }

    private static func sameQuota(_ lhs: QuotaWindow, _ rhs: QuotaWindow) -> Bool {
        // Credits have independent spend-control, balance and reset-bank buckets.
        lhs.type == rhs.type && (lhs.type != .credits || lhs.bucketKey == rhs.bucketKey)
    }

    private func collect(_ accounts: [ProviderAccount]) async throws -> AccountCollection {
        var result = AccountCollection()
        for account in accounts {
            var accountHasLogs = false
            for profile in account.profiles {
                let logs = try discoverLogSources(in: profile.root)
                accountHasLogs = accountHasLogs || !logs.isEmpty
                let aggregate = await parser.parse(logSources: logs)
                result.profiles.append(CodexIdentityAttribution.Profile(
                    account: account,
                    profile: profile,
                    aggregate: aggregate
                ))
                result.aggregates.append(aggregate)
                result.warnings.append(contentsOf: aggregate.warnings)
            }
            if !accountHasLogs {
                result.warnings.append(ProviderWarning(
                    message: "No Codex session logs found for \(account.label)",
                    level: .info
                ))
            }
        }
        if accounts.isEmpty {
            result.warnings.append(ProviderWarning(
                message: "No Codex session logs found",
                level: .info
            ))
        }
        return result
    }

    private func costUsage(for models: [String: TokenUsage]) async -> (usage: CostUsage, warnings: [ProviderWarning]) {
        Task { [pricing] in await pricing.refreshIfStale() }
        var amounts: [Double] = []
        var hasUnpricedTokens = false
        for (model, tokens) in models where (tokens.totalTokens ?? 0) > 0 {
            if let amount = await pricing.cost(model: model, tokens: tokens) {
                amounts.append(amount)
            } else {
                hasUnpricedTokens = true
            }
        }
        let warnings = hasUnpricedTokens ? [ProviderWarning(
            message: "Some Codex models have no public rate; estimated cost covers priced models only.",
            level: .info
        )] : []
        let usage = amounts.isEmpty
            ? CostUsage(confidence: .unavailable)
            : CostUsage(amount: amounts.reduce(0, +), currency: "USD", confidence: .estimated)
        return (usage, warnings)
    }

    public func discoverLogSources() async throws -> [LogSource] {
        try discoverer.discover(context: discoveryContext)
            .flatMap { try discoverLogSources(for: $0) }
            .sorted { $0.url.path < $1.url.path }
    }

    private func discoverLogSources(for account: ProviderAccount) throws -> [LogSource] {
        try account.profiles.flatMap { try discoverLogSources(in: $0.root) }
            .sorted { $0.url.path < $1.url.path }
    }

    private func discoverLogSources(in codexDirectory: URL) throws -> [LogSource] {
        let sessionsDirectory = codexDirectory.appendingPathComponent("sessions", isDirectory: true)
        guard fileManager.fileExists(atPath: sessionsDirectory.path) else { return [] }
        guard let enumerator = fileManager.enumerator(
            at: sessionsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var sources: [LogSource] = []
        while let file = enumerator.nextObject() as? URL {
            guard CodexRolloutFiles.accepts(file) else { continue }
            let values = try? file.resourceValues(
                forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
            )
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            sources.append(LogSource(
                providerID: id,
                url: file,
                sessionID: CodexRolloutFiles.sessionID(file),
                lastModified: values?.contentModificationDate
            ))
        }
        return CodexRolloutFiles.preferringPlain(sources)
    }

    public func updateCalendar(_ calendar: Calendar) async {
        await parser.updateCalendar(calendar)
    }

}

extension CodexProvider: CalendarAwareProvider {}

// Live-quota helpers, including Tokei's own ChatGPT sign-in (`CodexSignIn`).
extension CodexProvider {
    private func applyLiveReading(_ usage: ProviderAccountUsage) -> ProviderAccountUsage {
        guard let accountID = usage.accountID,
              let reading = ownedReading?.accountID == accountID ? ownedReading : liveReadings[accountID]
        else { return usage }
        let liveWindows = reading.windows.filter { live in
            let logs = usage.quotaWindows.filter { Self.sameQuota($0, live) }
            return (live.observedAt ?? .distantPast) > (logs.compactMap(\.observedAt).max() ?? .distantPast)
        }
        guard !liveWindows.isEmpty else { return usage }
        let logOnly = usage.quotaWindows.filter { log in !liveWindows.contains { Self.sameQuota(log, $0) } }
        return ProviderAccountUsage(
            id: usage.id, accountID: usage.accountID, selector: usage.selector,
            label: usage.label, quotaWindows: liveWindows + logOnly, todayUsage: usage.todayUsage,
            dailyTotals: usage.dailyTotals, configDirectories: usage.configDirectories,
            unreadableDirectories: usage.unreadableDirectories, quotaStatus: .eligible
        )
    }

    /// Reads quota through Tokei's own sign-in, at most every five minutes. Signing in or out
    /// changes the folder, which drops every throttle and reading so the change shows at once.
    private func refreshOwnedReading(_ client: CodexRateLimitClient) async {
        let stamp = currentSignInStamp()
        if stamp != signInStamp {
            signInStamp = stamp
            ownedReading = nil
            ownedProbeAt = nil
            liveReadings = [:]
            lastProbeAt = [:]
        }
        guard let signInHome, stamp != nil else {
            ownedReading = nil
            return
        }
        let date = now()
        if let ownedProbeAt, date.timeIntervalSince(ownedProbeAt) < 300 { return }
        ownedProbeAt = date
        let result: Result<CodexRateLimitClient.Reading, Error>
        do { result = .success(try await client.fetch(root: signInHome)) } catch { result = .failure(error) }
        // A reply that lands after a sign-out or a new sign-in belongs to a login that is gone.
        guard stamp == signInStamp, stamp == currentSignInStamp() else { return }
        switch result {
        case .success(let reading) where Self.hasQuota(reading):
            ownedReading = reading
            ownedProbeAt = now()
        case .success, .failure(CodexRateLimitClient.ProbeError.invalidResponse):
            // Codex answered without quota (an expired or empty login): stop using it.
            ownedReading = nil
        case .failure:
            break  // Codex did not answer; keep the last good reading.
        }
    }

    /// The sign-in folder's file number, or nil when there is no folder.
    private func currentSignInStamp() -> Int? {
        signInHome.flatMap { (try? fileManager.attributesOfItem(atPath: $0.path))?[.systemFileNumber] as? Int }
    }

    /// A ChatGPT sign-in whose account no CLI profile on this Mac uses still gets its row.
    private func signedInOnlyUsage(currentIDs: Set<String>) -> [ProviderAccountUsage] {
        guard let ownedReading, let signInHome,
              !(ownedReading.accountID.map(currentIDs.contains) ?? false) else { return [] }
        return [ProviderAccountUsage(
            id: signInHome.path, accountID: ownedReading.accountID, label: "ChatGPT sign-in",
            quotaWindows: ownedReading.windows, todayUsage: UsageWindows.emptyUsage(.localParsed),
            quotaStatus: .eligible
        )]
    }

    private static func hasQuota(_ reading: CodexRateLimitClient.Reading) -> Bool {
        reading.windows.contains { UtilizationEngine.usedPercent(from: $0) != nil }
    }
}
