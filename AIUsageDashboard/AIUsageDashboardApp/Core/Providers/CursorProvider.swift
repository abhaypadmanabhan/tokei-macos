import Foundation

public actor CursorProvider: UsageProvider {
    public static let encryptedSignInWarning = "Grok Build keeps its sign-in encrypted in the macOS keychain, so Tokei "
        + "can't read Grok Build usage online."

    public let id: ProviderID = .cursor
    public let displayName: String = "Grok Build"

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
    private let grokBillingClient: any GrokBillingClient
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
        grokBillingClient: any GrokBillingClient = GrokBillingClientImpl(),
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
        self.grokBillingClient = grokBillingClient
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

    private func legacySnapshot(
        state: CursorStateDBParser.OfflineState,
        networkUsageEnabled: Bool
    ) async -> ProviderSnapshot {
        var warnings = state.warnings
        var serverMembership: String?
        var encryptedSession = false, onlineRequestFailed = false

        // Without online usage, token counts stay unavailable; the state DB has only code-line counts.
        // The export may not span all history, so lifetime usage always remains unavailable.
        var quotaWindows: [QuotaWindow] = []
        var quotaState = QuotaFetchState(status: .disabled)
        var onlineUsage: OnlineUsage?

        if networkUsageEnabled, let usageClient {
            switch await fetchOnlineUsage(accessToken: state.accessToken, usageClient: usageClient) {
            case .success(let online):
                quotaState = QuotaFetchState(status: .eligible)
                onlineUsage = online
                serverMembership = online.summary?.membershipType
                quotaWindows = online.quotaWindows(planLabel: state.planLabel, membershipType: state.membershipType)
            case .encryptedSession:
                encryptedSession = true
            case .missingSession:
                quotaState = QuotaFetchState(status: .expiredCredentials)
                warnings.append(ProviderWarning(message: "Open Grok Build and sign in to see usage.", level: .warning))
            case .failure(let failure, let membership):
                onlineRequestFailed = true
                serverMembership = membership
                quotaState = failure
                warnings.append(ProviderWarning(
                    message: "Could not read Grok Build online usage. Falling back to offline data.",
                    level: .warning
                ))
            }
        }

        await enrichQuota(
            plan: QuotaPlan(server: serverMembership, saved: state.membershipType, encrypted: encryptedSession,
                            requestFailed: onlineRequestFailed),
            networkUsageEnabled: networkUsageEnabled,
            windows: &quotaWindows, state: &quotaState, warnings: &warnings
        )
        let today = onlineUsage?.today ?? .unavailable

        return ProviderSnapshot(
            providerID: id,
            displayName: displayName,
            authStatus: state.isAuthenticated || !quotaWindows.isEmpty ? .authenticated : .unauthenticated,
            quotaWindows: quotaWindows,
            todayUsage: today,
            weekUsage: onlineUsage?.week ?? .unavailable,
            monthUsage: onlineUsage?.month,
            costUsage: onlineUsage?.cost,
            warnings: warnings,
            lastSyncedAt: Date(),
            dailyTotals: onlineUsage.flatMap { $0.dailyTotals.isEmpty ? nil : $0.dailyTotals },
            hourlyTotals: onlineUsage?.hourlyTotals,
            accounts: [quotaState.account(provider: id, windows: quotaWindows, today: today)],
            dailyCacheReadTotals: onlineUsage?.dailyCacheReads
        )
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
            message = "Grok Build CLI credentials were rejected. Sign in to the Grok Build CLI again."
        case .unsupported:
            status = .noQuotaSource
            message = "This Grok Build account does not report plan limits."
        case .unavailable:
            status = .requestFailed
            message = "Grok Build could not read plan limits."
        }
        warnings.append(ProviderWarning(message: message, level: .warning))
        if state.status == .disabled { state = QuotaFetchState(status: status) }
    }

    // MARK: - Online usage

    private enum OnlineFetch {
        case success(OnlineUsage)
        case encryptedSession
        case missingSession
        case failure(QuotaFetchState, String?)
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

        func quotaWindows(planLabel: String?, membershipType: String?) -> [QuotaWindow] {
            summary?.quotaWindows(
                observedAt: summaryObservedAt,
                fallbackLabel: planLabel,
                planMembership: membershipType
            ) ?? []
        }
    }

    private func fetchOnlineUsage(accessToken: String?, usageClient: CursorUsageClient) async -> OnlineFetch {
        if let accessToken, CursorSession.isEncryptedAtRest(accessToken) { return .encryptedSession }
        guard let token = accessToken,
              let cookie = CursorSession.cookie(jwt: token) else {
            return .missingSession
        }

        // Await the summary independently so CSV failure cannot discard server membership.
        async let csvResult = usageClient.fetchUsageEventsCSV(cookie: cookie)
        let summaryResponse = await fetchSummarySafely(cookie: cookie, usageClient: usageClient)
        do {
            let csv = try await csvResult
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
            return .failure(QuotaFetchState(error: error, now: now()),
                            summaryResponse.flatMap { CursorUsageSummary.decode($0.payload)?.membershipType })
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

extension CursorProvider {
    private struct QuotaPlan {
        let server: String?
        let saved: String?
        let encrypted: Bool
        let requestFailed: Bool
    }

    private func enrichQuota(
        plan: QuotaPlan, networkUsageEnabled: Bool,
        windows: inout [QuotaWindow], state: inout QuotaFetchState, warnings: inout [ProviderWarning]
    ) async {
        // A successful summary owns plan selection even when the token CSV failed.
        let reported = plan.server?.trimmingCharacters(in: .whitespacesAndNewlines)
        let membership = (reported?.isEmpty == false ? reported : plan.saved)?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let canUseUnified = membership == nil || membership == ""
            || CursorUsageSummary.isSuperGrokPlan(membership)
        var unifiedWindows: [QuotaWindow]?
        let unifiedEnabled = networkUsageEnabled && canUseUnified
            && userDefaultsReader.bool(forKey: GrokProvider.networkUsageEnabledKey)
        if unifiedEnabled { unifiedWindows = await unifiedBillingWindows(warnings: &warnings) }
        if plan.encrypted {
            warnings += encryptedSessionWarnings(
                membershipType: membership, poolVisible: unifiedWindows?.isEmpty == false
            )
        }
        let failedState = state
        await mergeCLILimits(
            networkUsageEnabled: networkUsageEnabled, windows: &windows, state: &state, warnings: &warnings
        )
        if let unifiedWindows {
            windows = unifiedWindows
            state = QuotaFetchState(status: .eligible)
        }
        // Actual request failures retain history even when CLI limits are fresh.
        // Missing desktop sign-in alone must not disqualify a CLI-only account.
        if plan.requestFailed || unifiedWindows != nil,
           [.requestFailed, .cooldown, .expiredCredentials].contains(failedState.status) {
            state = failedState
        }
    }

    private func encryptedSessionWarnings(membershipType: String?, poolVisible: Bool) -> [ProviderWarning] {
        var warnings: [ProviderWarning] = []
        if CursorUsageSummary.isSuperGrokPlan(membershipType) {
            warnings.append(ProviderWarning(message: SharedQuotaPool.superGrokNotice, level: .info))
        }
        let pool = CursorUsageSummary.isSuperGrokPlan(membershipType) && !poolVisible
            ? " Your Super plan uses the shared \(SharedQuotaPool.superGrokLabel); turn on Grok usage to see it."
            : ""
        warnings.append(ProviderWarning(
            message: Self.encryptedSignInWarning + pool,
            level: .warning
        ))
        return warnings
    }

    public func fetchSnapshot() async throws -> ProviderSnapshot {
        let networkUsageEnabled = userDefaultsReader.bool(forKey: "cursorNetworkUsageEnabled")
        let state = await parser.parse(stateDatabaseURL: stateDatabaseURL, includeAccessToken: networkUsageEnabled)
        return await legacySnapshot(state: state, networkUsageEnabled: networkUsageEnabled)
    }

    /// Both opt-ins are checked by the caller before the existing billing client reads a login.
    private func unifiedBillingWindows(warnings: inout [ProviderWarning]) async -> [QuotaWindow]? {
        do {
            let payload = try await grokBillingClient.fetchBilling()
            guard let summary = GrokBillingSummary.decode(payload) else {
                throw GrokBillingError.unexpectedResponse
            }
            guard summary.isUnifiedPool == true else {
                if summary.isUnifiedPool == nil {
                    warnings.append(ProviderWarning(message: SharedQuotaPool.unknownGrokFamilyNotice, level: .info))
                }
                warnings.append(ProviderWarning(message: "Usage source: legacy Cursor billing.", level: .info))
                return nil
            }
            let windows = summary.quotaWindows(observedAt: now()).map { window in
                QuotaWindow(
                    providerID: id, type: window.type, used: window.used, limit: window.limit,
                    remaining: window.remaining, resetAt: window.resetAt, confidence: window.confidence,
                    source: window.source, label: window.label, bucketKey: window.bucketKey,
                    observedAt: window.observedAt, windowDuration: window.windowDuration
                )
            }
            guard !windows.isEmpty else { throw GrokBillingError.unexpectedResponse }
            warnings.append(ProviderWarning(message: "Usage source: Grok billing (unified plan).", level: .info))
            return windows
        } catch {
            warnings.append(ProviderWarning(
                message: "Grok billing unavailable. Usage source: legacy Cursor fallback.", level: .warning
            ))
            return nil
        }
    }

}
