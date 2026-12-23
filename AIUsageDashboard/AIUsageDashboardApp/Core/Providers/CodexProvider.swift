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
    private let baseContext: DiscoveryContext
    private let now: @Sendable () -> Date
    private let liveQuotaClient: CodexRateLimitClient?
    private let userDefaultsReader: ProviderUserDefaultsReader
    private var liveReadings: [String: CodexRateLimitClient.Reading] = [:]
    private var lastProbeAt: [String: Date] = [:]
    private var identityAttribution = CodexIdentityAttribution()

    private struct AccountCollection {
        var profiles: [CodexIdentityAttribution.Profile] = []
        var aggregates: [CodexJSONLParser.AggregateUsage] = []
        var warnings: [ProviderWarning] = []
    }

    public init(
        fileManager: FileManager = .default,
        parser: CodexJSONLParser = .init(cacheURL: CodexJSONLParser.defaultCacheURL),
        codexDirectory: URL? = nil,
        pricing: PricingService = .shared,
        homeDirectory: URL? = nil,
        registeredDirectories: [URL] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        discoverer: any AccountDiscovering = CodexAccountDiscoverer(),
        now: @escaping @Sendable () -> Date = Date.init,
        liveQuotaClient: CodexRateLimitClient? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        self.fileManager = fileManager
        self.parser = parser
        self.pricing = pricing
        self.discoverer = discoverer
        self.now = now
        self.liveQuotaClient = liveQuotaClient
        self.userDefaultsReader = ProviderUserDefaultsReader(userDefaults)

        let home = homeDirectory ?? codexDirectory?.deletingLastPathComponent()
            ?? fileManager.homeDirectoryForCurrentUser
        let registered = codexDirectory.map { [$0] } ?? registeredDirectories
        let inherited = codexDirectory == nil
            ? environment["CODEX_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            : nil
        self.baseContext = DiscoveryContext(
            home: home,
            registeredRoots: registered,
            inheritedRoot: inherited,
            fileManager: fileManager
        )
    }

    public func detectAvailability() async -> ProviderAvailability {
        ((try? discoverer.discover(context: discoveryContext)) ?? []).isEmpty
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
        return hasAuth ? .authenticated : .unauthenticated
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
            headlineAccountID: headline?.account.id,
            dailyCacheReadTotals: UsageAggregation.merge(collected.aggregates.map { aggregate in
                aggregate.dailyUsage.compactMapValues(\.cacheReadTokens)
            }),
            dailyAllKindTotals: UsageAggregation.merge(collected.aggregates.map(\.dailyReportedTotals))
        )
    }

    private func enrichQuota(
        _ usages: [ProviderAccountUsage],
        accounts: [ProviderAccount]
    ) async -> [ProviderAccountUsage] {
        guard let liveQuotaClient,
              userDefaultsReader.bool(forKey: Self.liveQuotaEnabledKey, defaultValue: true) else { return usages }
        // Only original provider roots may launch the CLI. Settings adds log readers only.
        let liveRoots = Set(([baseContext.home.appendingPathComponent(".codex")]
            + baseContext.registeredRoots + [baseContext.inheritedRoot].compactMap { $0 })
            .map { $0.standardizedFileURL.path })
        let probes = accounts.compactMap { account -> (id: String, root: URL)? in
            guard let profile = account.profiles.first(where: { liveRoots.contains($0.root.path) }) else { return nil }
            return (account.id, profile.root)
        }
        let currentIDs = Set(probes.map(\.id))
        liveReadings = liveReadings.filter { currentIDs.contains($0.key) }
        lastProbeAt = lastProbeAt.filter { currentIDs.contains($0.key) }
        for account in probes {
            let date = now()
            if let previous = lastProbeAt[account.id], date.timeIntervalSince(previous) < 300 { continue }
            // Stamp before suspending, so another refresh cannot spawn for this account.
            lastProbeAt[account.id] = date
            // A failed/mismatched probe never clears the last good reading, and a
            // profile that switched identities during the request cannot borrow it.
            if let reading = try? await liveQuotaClient.fetch(root: account.root),
               reading.accountID == account.id,
               reading.windows.contains(where: { UtilizationEngine.usedPercent(from: $0) != nil }) {
                liveReadings[account.id] = reading
                lastProbeAt[account.id] = now()
            }
        }
        return usages.map { usage in
            guard let accountID = usage.accountID, let reading = liveReadings[accountID] else { return usage }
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
        for (model, tokens) in models where (tokens.allTokensIncludingCacheReads ?? 0) > 0 {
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

    /// Retry must re-read live quota even inside the five-minute automatic cadence,
    /// including after a failed probe that already stamped `lastProbeAt`.
    public func prepareForUserRefresh() async {
        lastProbeAt.removeAll()
    }
}

extension CodexProvider: CalendarAwareProvider {}
extension CodexProvider: UserRefreshAwareProvider {}

extension CodexProvider {
    public static let localProfilesKey = "codexLocalProfiles"

    /// Used in both a path component and a copyable shell command.
    public static func isValidProfileName(_ name: String) -> Bool {
        (1...48).contains(name.utf8.count) && name.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private var discoveryContext: DiscoveryContext {
        let names = userDefaultsReader.stringArray(forKey: Self.localProfilesKey)
        guard !names.isEmpty else { return baseContext }
        let roots = names.filter(Self.isValidProfileName).compactMap { name -> URL? in
            let root = baseContext.home.appendingPathComponent(".codex-\(name)", isDirectory: true)
            let sessions = root.appendingPathComponent("sessions", isDirectory: true)
            guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  (try? sessions.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  (try? sessions.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            return root
        }
        return DiscoveryContext(
            home: baseContext.home, registeredRoots: baseContext.registeredRoots + roots,
            inheritedRoot: baseContext.inheritedRoot, fileManager: fileManager
        )
    }
}
