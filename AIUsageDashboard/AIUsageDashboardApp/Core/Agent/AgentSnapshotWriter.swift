import Foundation
import os

/// Writes the public `agent-snapshot.json` after every refresh cycle (issue #57).
///
/// It maps the snapshots Tokei already collects into the versioned public schema
/// (`AgentSnapshot`) and writes it atomically to
/// `~/Library/Application Support/AIUsageDashboard/agent-snapshot.json`. The mapping
/// (`buildSnapshot`) is pure and static so it can be unit-tested without touching disk.
///
/// SECURITY: the allowlist in `AgentSnapshot` and docs/08 includes local profile paths
/// and process selectors. No raw provider responses, tokens or credentials leave here.
public actor AgentSnapshotWriter {
    public static let shared = AgentSnapshotWriter()

    private static let log = Logger(subsystem: "ai.padzy.tokei", category: "AgentSnapshotWriter")

    private let directory: URL
    private let fileURL: URL
    private let encoder = AgentSnapshot.makeEncoder()

    /// - Parameter directory: overrides the app-support location (tests inject a temp dir).
    public init(directory: URL? = nil, fileName: String = AgentSnapshot.defaultFileName) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = base.appendingPathComponent(
                AgentSnapshot.defaultDirectoryName, isDirectory: true
            )
        }
        self.fileURL = self.directory.appendingPathComponent(fileName, isDirectory: false)
    }

    /// Where this writer persists — exposed for tests and diagnostics.
    public var location: URL { fileURL }

    /// Build the public snapshot from the latest provider snapshots and write it
    /// atomically. Returns whether the write succeeded; a failure is logged, never
    /// thrown, so it can't take down a refresh cycle.
    @discardableResult
    public func write(from snapshots: [ProviderSnapshot], generatedAt: Date = Date(),
                      burn: BurnSnapshot? = nil, quotaSamples: [QuotaSample],
                      excludedProviders: Set<ProviderID>? = nil) -> Bool {
        persist(Self.buildSnapshot(from: snapshots, generatedAt: generatedAt, burn: burn,
                                   quotaSamples: quotaSamples,
                                   excludedProviders: excludedProviders
                                       ?? RoutingPreferences.excludedProviders(now: generatedAt)))
    }

    // MARK: - Pure mapping (internal stores → public schema)

    /// Map `[ProviderSnapshot]` to the public `AgentSnapshot`. Pure — no I/O, no clock
    /// beyond the injected `generatedAt` — so schema encoding is directly testable.
    public static func buildSnapshot(
        from snapshots: [ProviderSnapshot], generatedAt: Date, burn: BurnSnapshot? = nil,
        quotaSamples: [QuotaSample], excludedProviders: Set<ProviderID> = []
    ) -> AgentSnapshot {
        let snapshots = SharedQuotaPool.deduplicated(snapshots, now: generatedAt)
        let headlineDecisions = Dictionary(
            uniqueKeysWithValues: snapshots.compactMap { snapshot -> (ProviderID, AccountQuotaDecision)? in
                guard let accounts = snapshot.accounts,
                      let decision = AccountQuotaDecision.headline(
                        among: accounts,
                        providerID: snapshot.providerID,
                        now: generatedAt
                      ) else { return nil }
                return (snapshot.providerID, decision)
            }
        )
        let providers = snapshots.map {
            agentProvider(
                from: $0,
                generatedAt: generatedAt,
                headlineDecision: headlineDecisions[$0.providerID]
            )
        }
        let aggregate = UtilizationEngine.aggregate(from: snapshots)?.usedPercent
        let utilizations = snapshots.flatMap { snapshot -> [Utilization] in
            let windows = headlineDecisions[snapshot.providerID]?.account.quotaWindows
                ?? snapshot.quotaWindows
            return windows.compactMap { Utilization(window: $0, providerID: snapshot.providerID) }
        }
        let displayNames = Dictionary(
            snapshots.map { ($0.providerID, $0.displayName) },
            uniquingKeysWith: { first, _ in first }
        )
        let routingSnapshots = snapshots.filter { !excludedProviders.contains($0.providerID) }
        let recommendation = AgentRecommendationEngine.recommend(
            from: utilizations.filter { !excludedProviders.contains($0.providerID) },
            displayNames: displayNames,
            providers: providers.filter { !excludedProviders.map(\.rawValue).contains($0.id) },
            now: generatedAt
        )
        return AgentSnapshot(
            generatedAt: generatedAt,
            providers: providers,
            aggregateUtilizationPercent: aggregate,
            recommendation: recommendation,
            burn: agentBurn(from: routingSnapshots, generatedAt: generatedAt, burn: burn),
            route: agentRoute(from: snapshots, now: generatedAt, excludedProviders: excludedProviders),
            paidCapacityUsed: PaidCapacityUsed.calculate(snapshots: snapshots, samples: quotaSamples, now: generatedAt)
        )
    }

    private static func agentBurn(
        from snapshots: [ProviderSnapshot], generatedAt: Date, burn: BurnSnapshot?
    ) -> AgentBurn {
        AgentBurn(
            expiring: ExpiringHeadroomFinder.find(in: snapshots, now: generatedAt).map {
                AgentBurnWindow(provider: $0.providerID.rawValue, providerName: $0.providerName,
                                accountID: $0.accountID, type: $0.windowType.rawValue,
                                label: AgentSnapshot.publicQuotaText($0.windowLabel), usedPercent: $0.usedPercent,
                                unusedPercent: $0.unusedPercent, resetAt: $0.resetAt, observedAt: $0.observedAt)
            },
            streak: burn.map { AgentBurnStreak(current: $0.streak.current, todayHit: $0.streak.todayHit) },
            today: burn.map {
                AgentBurnToday(valueUSD: $0.today.valueUSD,
                               goal: $0.today.goal.map { AgentBurnGoal(unit: $0.unit.rawValue, target: $0.target) },
                               progress: $0.today.progress)
            }
        )
    }

    private static func agentRoute(
        from snapshots: [ProviderSnapshot], now: Date, excludedProviders: Set<ProviderID>
    ) -> AgentRoute {
        let route = RoutePlan.make(snapshots: snapshots, now: now, excludedProviders: excludedProviders).agentRoute
        let candidates = MorningBriefing.candidates(snapshots: snapshots, now: now,
                                                   excludedProviders: excludedProviders)
        let goingToWaste = candidates.compactMap { window -> AgentWasteWindow? in
            guard let observedAt = window.observedAt else { return nil }
            return AgentWasteWindow(provider: window.providerID.rawValue,
                                    accountLabel: window.accountLabel.map {
                                        AgentBurnWindow.isPlainLabel($0) && !$0.contains("/") ? $0 : "account"
                                    },
                                    windowType: window.windowType.rawValue,
                                    windowLabel: AgentSnapshot.publicQuotaText(window.windowLabel),
                                    unusedPercent: window.unusedPercent, resetAt: window.resetAt,
                                    observedAt: observedAt)
        }
        return AgentRoute(generatedAt: route.generatedAt, rows: route.rows, unknown: route.unknown,
                          goingToWaste: goingToWaste)
    }

    private static func agentProvider(
        from snapshot: ProviderSnapshot,
        generatedAt: Date,
        headlineDecision: AccountQuotaDecision?
    ) -> AgentProvider {
        let headlineAccountID = headlineDecision.map {
            AccountQuotaDecision.stableID(for: $0.account, providerID: snapshot.providerID)
        }
        return AgentProvider(
            id: snapshot.providerID.rawValue,
            displayName: snapshot.displayName,
            windows: (headlineDecision?.account.quotaWindows ?? snapshot.quotaWindows)
                .compactMap { agentWindow(from: $0, generatedAt: generatedAt) },
            tokensToday: snapshot.todayUsage.totalTokens,
            lastUpdated: snapshot.lastSyncedAt,
            // Absent rather than empty for single-account providers, so nothing changes
            // for readers that never had this field.
            accounts: snapshot.accounts.map { accounts in
                accounts.map {
                    agentAccount(from: $0, providerID: snapshot.providerID, generatedAt: generatedAt)
                }
            },
            headlineAccountID: headlineAccountID,
            cacheReadTokensToday: snapshot.todayUsage.cacheReadTokens,
            planLabel: AgentSnapshot.publicQuotaText(UtilizationEngine.planLabel(from: snapshot.warnings))
        )
    }

    private static func agentAccount(
        from account: ProviderAccountUsage,
        providerID: ProviderID,
        generatedAt: Date
    ) -> AgentAccount {
        let decision = AccountQuotaDecision.evaluate(
            account,
            providerID: providerID,
            now: generatedAt
        )
        let projectedWindows = account.quotaWindows.enumerated().compactMap { sourceIndex, window in
            agentWindow(from: window, generatedAt: generatedAt).map { (sourceIndex: sourceIndex, window: $0) }
        }
        let publicBindingWindowIndex = decision.bindingWindowIndex.flatMap { sourceIndex in
            projectedWindows.firstIndex { $0.sourceIndex == sourceIndex }
        }
        return AgentAccount(
            id: account.id,
            label: account.label,
            windows: projectedWindows.map(\.window),
            tokensToday: account.todayUsage.totalTokens,
            accountID: AccountQuotaDecision.stableID(for: account, providerID: providerID),
            selector: account.selector?.executable(forProvider: providerID.rawValue),
            quota: AgentAccountQuota(
                status: decision.status.rawValue,
                usedPercent: decision.usedPercent,
                headroomPercent: decision.headroomPercent,
                bindingWindowIndex: publicBindingWindowIndex,
                validUntil: decision.validUntil,
                reasonCode: quotaReasonCode(for: decision, account: account)
            )
        )
    }

    private static func quotaReasonCode(
        for decision: AccountQuotaDecision,
        account: ProviderAccountUsage
    ) -> String? {
        guard decision.status == .unknown else { return nil }
        return account.quotaWindows.compactMap(UtilizationEngine.usedPercent(from:)).isEmpty
            ? "no_quota_reading"
            : "untrusted_reading"
    }

    /// A window becomes public only when it has a computable percentage — the same
    /// rule the utilization spine uses (`UtilizationEngine.usedPercent`), replicated
    /// here to keep `source` (which the spine drops) and avoid widening its API.
    private static func agentWindow(from window: QuotaWindow, generatedAt: Date) -> AgentWindow? {
        guard let percent = UtilizationEngine.usedPercent(from: window) else { return nil }
        let pace = QuotaPace(window: window, now: generatedAt)
        return AgentWindow(
            type: window.type.rawValue,
            usedPercent: percent,
            resetsAt: window.resetAt,
            confidence: publicConfidence(window.confidence),
            source: AgentSnapshot.publicQuotaText(window.source) ?? "Tokei",
            observedAt: window.observedAt,
            label: AgentSnapshot.publicQuotaText(window.label),
            bucketKey: AgentSnapshot.publicQuotaText(window.bucketKey),
            windowSeconds: QuotaPace.duration(for: window.type, reported: window.windowDuration),
            pace: pace.map { AgentWindowPace(state: $0.state.rawValue,
                                             elapsedPercent: $0.elapsedPercent, deltaPoints: $0.delta) },
            forecast: pace.map { publicForecast($0.forecast) }
        )
    }

    private static func publicForecast(_ forecast: QuotaPace.Forecast) -> AgentWindowForecast {
        switch forecast {
        case .tooEarly: return AgentWindowForecast(kind: "tooEarly")
        case .lastsToReset: return AgentWindowForecast(kind: "lastsToReset")
        case .exhausted: return AgentWindowForecast(kind: "exhausted")
        case .runsOut(let date): return AgentWindowForecast(kind: "runsOut", runsOutAt: date)
        }
    }

    /// Collapse the internal five-level confidence to the three public labels agents
    /// reason about: `official | local_estimate | unavailable`.
    private static func publicConfidence(_ confidence: MetricConfidence) -> String {
        switch confidence {
        case .exact, .providerReported: return "official"
        case .localParsed, .estimated: return "local_estimate"
        case .unavailable: return "unavailable"
        }
    }

    // MARK: - Atomic persistence

    private func persist(_ snapshot: AgentSnapshot) -> Bool {
        do {
            let data = try encoder.encode(snapshot)
            try SecureFileWriter.write(data, to: fileURL)
            return true
        } catch {
            Self.log.error("agent snapshot write failed")
            return false
        }
    }
}
