import Foundation

public actor CursorProvider: UsageProvider {
    public let id: ProviderID = .cursor
    public let displayName: String = "Cursor"

    public nonisolated var capabilities: ProviderCapabilities {
        if userDefaultsReader.bool(forKey: "cursorNetworkUsageEnabled") {
            return [.localLog, .quota, .tokenUsage, .providerEndpoint]
        }
        return [.localLog]
    }

    private let fileManager: FileManager
    private let stateDatabaseURL: URL
    private let parser: CursorStateDBParser
    private let usageClient: CursorUsageClient?
    private let limitsClient: CursorCLILimitsClient
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private let parseUsageEvents: @Sendable (String) -> [CursorUsageEvent]
    private nonisolated let userDefaultsReader: ProviderUserDefaultsReader

    public init(
        fileManager: FileManager = .default,
        stateDatabaseURL: URL? = nil,
        parser: CursorStateDBParser = .init(),
        usageClient: CursorUsageClient? = nil,
        limitsClient: CursorCLILimitsClient = .init(),
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = { Date() },
        userDefaults: UserDefaults = .standard,
        parseUsageEvents: @escaping @Sendable (String) -> [CursorUsageEvent] = { CursorUsageCSV.parseEvents($0) }
    ) {
        self.fileManager = fileManager
        self.stateDatabaseURL = stateDatabaseURL ?? fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        self.parser = parser
        self.usageClient = usageClient ?? CursorUsageClientImpl()
        self.limitsClient = limitsClient
        self.calendar = calendar
        self.now = now
        self.parseUsageEvents = parseUsageEvents
        self.userDefaultsReader = ProviderUserDefaultsReader(userDefaults)
    }

    public func detectAvailability() async -> ProviderAvailability {
        if fileManager.fileExists(atPath: stateDatabaseURL.path) { return .installed }
        return await limitsClient.hasCredentials() ? .installed : .notInstalled
    }

    public func authenticate() async throws -> AuthStatus {
        let state = await parser.parse(
            stateDatabaseURL: stateDatabaseURL,
            includeAccessToken: userDefaultsReader.bool(forKey: "cursorNetworkUsageEnabled")
        )
        if state.isAuthenticated { return .authenticated }
        return await limitsClient.hasCredentials() ? .unknown : .unauthenticated
    }

    public func fetchSnapshot() async throws -> ProviderSnapshot {
        let networkUsageEnabled = userDefaultsReader.bool(forKey: "cursorNetworkUsageEnabled")
        let state = await parser.parse(stateDatabaseURL: stateDatabaseURL, includeAccessToken: networkUsageEnabled)
        var warnings = state.warnings

        // Offline baseline: the state DB carries only accepted code-line counts, never
        // token counts. These stay as the fallback if the online path is off or fails.
        var quotaWindows: [QuotaWindow] = []
        var quotaState = QuotaFetchState(status: .disabled)
        var todayUsage: TokenUsage = .unavailable
        var weekUsage: TokenUsage = .unavailable
        var monthUsage: TokenUsage?
        var lifetimeUsage: TokenUsage?
        var costUsage: CostUsage?
        var dailyTotals: [Date: Int]?
        var dailyCacheReads: [Date: Int]?
        var hourlyTotals: [Date: Int]?

        if networkUsageEnabled, let usageClient {
            switch await fetchOnlineUsage(accessToken: state.accessToken, usageClient: usageClient) {
            case .success(let online):
                quotaState = QuotaFetchState(status: .eligible)
                // Real token usage supersedes the offline code-line stats.
                todayUsage = online.today
                weekUsage = online.week
                monthUsage = online.month
                lifetimeUsage = nil // the export may not span all history — don't claim lifetime.
                costUsage = online.cost
                dailyTotals = online.dailyTotals.isEmpty ? nil : online.dailyTotals
                dailyCacheReads = online.dailyCacheReads
                hourlyTotals = online.hourlyTotals
                if let summary = online.summary {
                    quotaWindows = summary.quotaWindows(
                        observedAt: online.summaryObservedAt,
                        fallbackLabel: state.planLabel,
                        planMembership: state.membershipType
                    )
                }
            case .encryptedSession:
                warnings += encryptedSessionWarnings(membershipType: state.membershipType)
            case .missingSession:
                quotaState = QuotaFetchState(status: .expiredCredentials)
                warnings.append(ProviderWarning(
                    message: "Open Cursor and sign in to see usage.",
                    level: .warning
                ))
            case .failure(let failure):
                quotaState = failure
                warnings.append(ProviderWarning(
                    message: "Could not read Cursor online usage. Falling back to offline data.",
                    level: .warning
                ))
            }
        }

        await mergeCLILimits(
            networkUsageEnabled: networkUsageEnabled, windows: &quotaWindows, state: &quotaState, warnings: &warnings
        )

        return ProviderSnapshot(
            providerID: id,
            displayName: displayName,
            authStatus: state.isAuthenticated || !quotaWindows.isEmpty ? .authenticated : .unauthenticated,
            quotaWindows: quotaWindows,
            todayUsage: todayUsage,
            weekUsage: weekUsage,
            monthUsage: monthUsage,
            lifetimeUsage: lifetimeUsage,
            costUsage: costUsage,
            warnings: warnings,
            lastSyncedAt: Date(),
            dailyTotals: dailyTotals,
            hourlyTotals: hourlyTotals,
            accounts: [quotaState.account(provider: id, windows: quotaWindows, today: todayUsage)],
            dailyCacheReadTotals: dailyCacheReads
        )
    }

    private func encryptedSessionWarnings(membershipType: String?) -> [ProviderWarning] {
        var warnings: [ProviderWarning] = []
        if CursorUsageSummary.isSuperGrokPlan(membershipType) {
            warnings.append(ProviderWarning(message: SharedQuotaPool.superGrokNotice, level: .info))
        }
        let pool = CursorUsageSummary.isSuperGrokPlan(membershipType)
            ? " Your Super plan uses the shared SuperGrok pool; turn on Grok usage to see it."
            : ""
        warnings.append(ProviderWarning(
            message: "Cursor keeps its sign-in encrypted in the macOS keychain, so Tokei "
                + "can't read Cursor usage online." + pool,
            level: .warning
        ))
        return warnings
    }

    /// CLI limits fill missing quota windows; online diagnostics and usage always survive.
    private func mergeCLILimits(
        networkUsageEnabled: Bool,
        windows: inout [QuotaWindow], state: inout QuotaFetchState, warnings: inout [ProviderWarning]
    ) async {
        guard networkUsageEnabled,
              await limitsClient.hasCredentials() else { return }
        let message: String
        let status: AccountQuotaStatus
        switch await limitsClient.fetch() {
        case .available(let cliWindows):
            if windows.isEmpty {
                windows = cliWindows
                state = QuotaFetchState(status: .eligible)
            }
            return
        case .signInRequired:
            status = .expiredCredentials
            message = "Cursor CLI credentials were rejected. Sign in to the Cursor CLI again."
        case .unsupported:
            status = .noQuotaSource
            message = "This Cursor account does not report plan limits."
        case .unavailable:
            status = .requestFailed
            message = "Cursor could not read plan limits."
        }
        warnings.append(ProviderWarning(message: message, level: .warning))
        if state.status == .disabled { state = QuotaFetchState(status: status) }
    }

    // MARK: - Online usage

    private enum OnlineFetch {
        case success(OnlineUsage)
        case encryptedSession
        case missingSession
        case failure(QuotaFetchState)
    }

    private struct OnlineUsage {
        let today: TokenUsage
        let week: TokenUsage
        let month: TokenUsage
        let cost: CostUsage?
        let dailyTotals: [Date: Int]
        /// Kept apart because `dailyTotals` excludes cache reads (issue #80).
        let dailyCacheReads: [Date: Int]
        let hourlyTotals: [Date: Int]?
        let summary: CursorUsageSummary?
        let summaryObservedAt: Date?
    }

    private func fetchOnlineUsage(accessToken: String?, usageClient: CursorUsageClient) async -> OnlineFetch {
        if let accessToken, CursorSession.isEncryptedAtRest(accessToken) { return .encryptedSession }
        guard let token = accessToken,
              let cookie = CursorSession.cookie(jwt: token) else {
            return .missingSession
        }

        do {
            // Tokens (fatal on failure) and the quota summary (best-effort) run together.
            async let csvResult = usageClient.fetchUsageEventsCSV(cookie: cookie)
            async let summaryData = fetchSummarySafely(cookie: cookie, usageClient: usageClient)

            let csv = try await csvResult
            let summaryResponse = await summaryData
            let responseTime = now()
            let events = parseUsageEvents(csv)
            let summary = summaryResponse.flatMap { CursorUsageSummary.decode($0.payload) }

            var windows = UsageWindows(calendar: calendar, referenceDate: responseTime,
                                       emptyConfidence: .providerReported)
            var totalCost = 0.0
            for event in events {
                windows.accumulate(
                    TokenUsage(
                        inputTokens: event.inputTokens,
                        outputTokens: event.outputTokens,
                        cacheReadTokens: event.cacheReadTokens,
                        cacheCreationTokens: event.cacheWriteTokens,
                        reasoningTokens: 0,
                        confidence: .providerReported
                    ),
                    timestamp: event.date,
                    dailyTotal: event.totalTokens
                )
                totalCost += event.cost
            }
            let windowed = windows.snapshot()

            return .success(OnlineUsage(
                today: windowed.today,
                week: windowed.week,
                month: windowed.month,
                // Cursor's CSV `Cost` is the amount actually billed; on included-usage
                // plans that is $0, so surface a cost only when there's real spend.
                // API-equivalent value (what these tokens would cost at API rates) is
                // the value engine's job, not this billed figure.
                cost: totalCost > 0 ? CostUsage(
                    amount: totalCost, currency: "USD", confidence: .providerReported
                ) : nil,
                dailyTotals: windowed.dailyTotals,
                dailyCacheReads: dailyCacheReads(events, before: windows.nextDayStartDate),
                hourlyTotals: windowed.hourlyTotals,
                summary: summary,
                summaryObservedAt: summary == nil ? nil : summaryResponse?.observedAt
            ))
        } catch {
            return .failure(QuotaFetchState(error: error, now: now()))
        }
    }

    /// Cache reads per day, on the same days `UsageWindows` counts (issue #80).
    private func dailyCacheReads(_ events: [CursorUsageEvent], before end: Date) -> [Date: Int] {
        var totals: [Date: Int] = [:]
        for event in events where event.date < end && event.cacheReadTokens > 0 {
            let day = calendar.startOfDay(for: event.date)
            totals[day] = TokenArithmetic.adding(totals[day, default: 0], event.cacheReadTokens)
        }
        return totals
    }

    /// The quota summary is enrichment, not the headline — a failure here must not
    /// discard the token usage we did fetch, so it never throws.
    private func fetchSummarySafely(
        cookie: String, usageClient: CursorUsageClient
    ) async -> (payload: Data, observedAt: Date)? {
        guard let payload = try? await usageClient.fetchUsageSummary(cookie: cookie) else { return nil }
        return (payload, now())
    }
}
