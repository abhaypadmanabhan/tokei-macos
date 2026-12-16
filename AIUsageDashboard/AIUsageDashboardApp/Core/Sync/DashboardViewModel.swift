import Foundation
import SwiftUI

@MainActor
public final class DashboardViewModel: ObservableObject {
    @Published public var snapshots: [ProviderSnapshot] = []
    @Published public var isLoading = false
    @Published public var errorMessage: String?
    @Published public var lastSyncedAt: Date?
    /// Selecting any provider always exits the Settings pane (they are one right-pane
    /// selection), so the invariant lives here rather than at every call site.
    @Published public var selectedProvider: ProviderID = .claudeCode {
        didSet { showingSettings = false }
    }
    /// When true the dashboard's right pane shows the in-app Settings surface instead
    /// of the selected provider's usage. Shared so the menu-bar entry can drive it too.
    @Published public var showingSettings = false {
        didSet { if !showingSettings { settingsFocus = nil } }
    }
    /// The provider whose setup rows Settings scrolls to when it opens ("Sign in again" ›
    /// Open setup); cleared once shown.
    @Published public var settingsFocus: ProviderID?
    @Published public private(set) var settingsAccountID: String?
    @Published public var range: UsageRange = .sevenDay
    /// True for an earlier run's snapshots or when a visible provider's live sync failed.
    /// Surfaces show the saved age instead of passing carried or missing readings off as current.
    @Published public private(set) var showingSavedSnapshots = false
    /// Saved launch previews use the newest visible sync time. After a failed live sync,
    /// use the oldest visible time, or `nil` if any visible provider has never synced.
    /// Also `nil` when not showing saved numbers.
    @Published public private(set) var savedSnapshotsDate: Date?
    /// The burn game's state for the current snapshots (contract 2026-11-14). WP-A's
    /// `BurnEngine` sets it after each refresh; surfaces only read it.
    @Published public internal(set) var burn: BurnSnapshot = .empty(now: Date())

    @Published public private(set) var routingExcludedProviders: Set<ProviderID>

    public func setSuggestInRouting(_ enabled: Bool, for provider: ProviderID) {
        if enabled {
            routingExcludedProviders.remove(provider)
        } else {
            routingExcludedProviders.insert(provider)
        }
        RoutingPreferences.save(routingExcludedProviders, in: burnDefaults)
        Task { await syncEngine.publishRoutingPreferences() }
    }

    let syncEngine: SyncEngine
    private let store: UsageStore
    private var calendar: Calendar
    /// Injected clock; internal so the pace extension reads the same "now".
    let now: @Sendable () -> Date
    private var updatesTask: Task<Void, Never>?
    private var timeZoneObserver: NSObjectProtocol?
    let burnStateStore: BurnStateStore
    let burnQuotaSeriesStore: QuotaSeriesStore
    let burnDefaults: UserDefaults
    let burnPricing: @Sendable () -> PricingEngine
    let notifyBurn: @Sendable (BurnSnapshot, Calendar) async -> Void
    var burnTask: Task<Void, Never>?
    /// A settings change arrived during a sync; `refresh` runs once more when it ends.
    private var refreshQueued = false
    var burnGeneration = 0

    public init(
        syncEngine: SyncEngine = .shared,
        store: UsageStore = .shared,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = { Date() },
        burnStateStore: BurnStateStore = .shared,
        quotaSeriesStore: QuotaSeriesStore = .shared,
        burnDefaults: UserDefaults = .standard,
        burnPricing: @escaping @Sendable () -> PricingEngine = { PricingEngine(table: PricingService.cachedTable()) },
        notifyBurn: @escaping @Sendable (BurnSnapshot, Calendar) async -> Void = {
            await NotificationEngine.shared.evaluateBurn($0, calendar: $1)
        }
    ) {
        self.syncEngine = syncEngine
        self.store = store
        self.calendar = calendar
        self.now = now
        self.burnStateStore = burnStateStore
        self.burnQuotaSeriesStore = quotaSeriesStore
        self.burnDefaults = burnDefaults
        self.routingExcludedProviders = RoutingPreferences.excludedProviders(in: burnDefaults)
        self.burnPricing = burnPricing
        self.notifyBurn = notifyBurn
    }

    deinit {
        updatesTask?.cancel()
        burnTask?.cancel()
    }

    /// Opens Settings at one provider's live-quota and sign-in rows.
    public func openSetup(for providerID: ProviderID) {
        settingsFocus = providerID
        settingsAccountID = snapshot(for: providerID)?.accounts?.first {
            $0.quotaStatus == .expiredCredentials
        }?.id
        showingSettings = true
    }

    /// One sync at a time: a second Retry click while one runs does not start another. A
    /// settings change (`afterSettingsChange`) is different: the running sync may have read
    /// the old setting (a live-quota switch just turned off), so one more sync follows it.
    public func refresh(afterSettingsChange: Bool = false) async {
        guard !isLoading else {
            if afterSettingsChange { refreshQueued = true }
            return
        }
        isLoading = true
        errorMessage = nil
        repeat {
            refreshQueued = false
            let live = await syncEngine.refreshFromUser()
            await applyLive(live)
        } while refreshQueued
        isLoading = false
    }

    /// Shows the numbers the last run saved, at once, while the first live sync (a minute
    /// or more on a cold launch) reads the logs. Does nothing once live numbers exist. A
    /// saved quota reading whose reset has passed is shown as unknown, never as current.
    public func loadSavedSnapshots() async {
        guard snapshots.isEmpty else { return }
        let saved = await store.allSnapshots()
        // A live sync may have landed while the store was read.
        guard snapshots.isEmpty, !saved.isEmpty else { return }
        let now = now()
        let order = Dictionary(uniqueKeysWithValues: ProviderID.allCases.enumerated().map { ($1, $0) })
        snapshots = SharedQuotaPool.deduplicated(saved, now: now)
            .map { SavedSnapshotAging.expiringPastResets($0, now: now) }
            .sorted { (order[$0.providerID] ?? 0) < (order[$1.providerID] ?? 0) }
        savedSnapshotsDate = visibleSnapshots.compactMap(\.lastSyncedAt).max()
        showingSavedSnapshots = true
        await recomputeBurn(saved: true)
    }

    private func applyLive(_ live: [ProviderSnapshot]) async {
        snapshots = live
        lastSyncedAt = now()
        showingSavedSnapshots = live.filter { !hiddenProviders.contains($0.providerID) }.contains { snapshot in
            snapshot.authStatus == .error
        }
        // An unknown age is older than a healthy provider's fresh reading.
        savedSnapshotsDate = showingSavedSnapshots && !visibleSnapshots.contains { $0.lastSyncedAt == nil }
            ? visibleSnapshots.compactMap(\.lastSyncedAt).min() : nil
        await recomputeBurn(saved: false)
    }

    /// Starts the file watcher and subscribes to sync results so auto-refreshes
    /// (and refreshes triggered elsewhere) update this view model. Idempotent.
    public func beginAutoSync() {
        installTimezoneHook()
        guard updatesTask == nil else { return }
        updatesTask = Task { [syncEngine, weak self] in
            let stream = syncEngine.updates
            await syncEngine.startAutoSync()
            for await snapshots in stream {
                guard let self else { return }
                await self.applyLive(snapshots)
            }
        }
    }

    public var claudeSnapshot: ProviderSnapshot? {
        snapshots.first { $0.providerID == .claudeCode }
    }

    public func snapshot(for providerID: ProviderID) -> ProviderSnapshot? {
        snapshots.first { $0.providerID == providerID }
    }

    public func isAvailable(_ providerID: ProviderID) -> Bool {
        guard let snapshot = snapshot(for: providerID) else { return false }
        if providerID == .claudeCode {
            return true
        }
        let nonUnavailableQuotaWindows = snapshot.quotaWindows.filter { $0.confidence != .unavailable }
        let hasTokens = snapshot.todayUsage.totalTokens != nil && snapshot.todayUsage.confidence != .unavailable && snapshot.todayUsage.totalTokens! > 0
        let hasCost = snapshot.costUsage?.amount != nil && snapshot.costUsage?.confidence != .unavailable
        // A provider is also "available" when it exposes a plan/tier signal (a `"Plan:"`
        // info warning) or local daily-activity totals, even with no token/quota/cost data —
        // e.g. Cursor offline (plan + accepted-lines). Without this, plan-only providers
        // render as UNAVAILABLE despite being connected.
        let hasPlanSignal = snapshot.warnings.contains {
            $0.level == .info && $0.message.range(of: "Plan:", options: [.caseInsensitive]) != nil
        }
        let hasDailyTotals = !(snapshot.dailyTotals?.isEmpty ?? true)
        return hasTokens || !nonUnavailableQuotaWindows.isEmpty || hasCost || hasPlanSignal || hasDailyTotals
    }

    public func selectNextProvider() {
        let available = ProviderID.allCases.filter { isAvailable($0) }
        guard !available.isEmpty else { return }
        if let currentIndex = available.firstIndex(of: selectedProvider) {
            let nextIndex = (currentIndex + 1) % available.count
            selectedProvider = available[nextIndex]
        } else {
            selectedProvider = available.first ?? .claudeCode
        }
    }

    public func selectPreviousProvider() {
        let available = ProviderID.allCases.filter { isAvailable($0) }
        guard !available.isEmpty else { return }
        if let currentIndex = available.firstIndex(of: selectedProvider) {
            let prevIndex = (currentIndex - 1 + available.count) % available.count
            selectedProvider = available[prevIndex]
        } else {
            selectedProvider = available.first ?? .claudeCode
        }
    }

    /// Today's token total for human-facing menu surfaces. Hidden providers are
    /// excluded the same way Overview excludes them (D13).
    public var menuBarTodayTotal: Int {
        visibleSnapshots.compactMap { snapshot in
            guard isAvailable(snapshot.providerID) else { return nil }
            return snapshot.todayUsage.totalTokens
        }.reduce(0, +)
    }

    /// Today's cache reads across the same providers, shown apart from the headline (issue #80).
    public var menuBarTodayCacheReads: Int {
        visibleSnapshots.compactMap { snapshot in
            guard isAvailable(snapshot.providerID) else { return nil }
            return snapshot.todayUsage.cacheReadTokens
        }.reduce(0) { TokenArithmetic.adding($0, max(0, $1)) }
    }

    var visibleSnapshots: [ProviderSnapshot] {
        snapshots.filter { !hiddenProviders.contains($0.providerID) }
    }

    /// D9: adopt the effective calendar when the timezone changes. Parser-cache
    /// rebuild stays with the parsers (WP-1); this hook is what the view model owns.
    private(set) var calendarGeneration = 0

    var analyticsTimeZone: TimeZone { calendar.timeZone }
    public func rangedCacheReads(for providerID: ProviderID) -> Int {
        let reference = now()
        let days = snapshot(for: providerID)?.cacheReadDays(now: reference, calendar: calendar) ?? [:]
        return UsageAnalytics.total(dailyTotals: days, range: range, calendar: calendar, now: reference)
    }

    var analyticsCalendar: Calendar { calendar }

    func noteEffectiveTimezoneChange(_ calendar: Calendar) {
        self.calendar = calendar
        calendarGeneration += 1
    }

    // MARK: - Utilization spine (additive, read-only — derived from `snapshots`)

    /// The unified live-quota % across providers, mapped from the current snapshots.
    /// Purely derived; does not change any published state.
    public var utilization: [Utilization] {
        UtilizationEngine.utilizations(from: snapshots)
    }

    /// The single "today's utilization across plans" aggregate, with the context
    /// (covered providers, coverage flag) needed to explain it. `nil` when no
    /// provider reports usable quota.
    public var aggregateUtilization: AggregateUtilization? {
        UtilizationEngine.aggregate(from: snapshots)
    }

    /// Convenience: just the aggregate percentage, `nil` when no coverage.
    /// "Today" is the product framing (the denominator of "am I maxxing today"),
    /// not a daily window — the underlying value is a horizon-agnostic peak across
    /// each provider's windows (see `AggregateUtilization`). The Maxxer Score (#23)
    /// owns whether to weight or split by horizon.
    public var aggregateUtilizationToday: Double? {
        aggregateUtilization?.usedPercent
    }

    // MARK: - Visual redesign analytics surface

    public var overviewTrend: [(date: Date, tokens: Int)] {
        UsageAnalytics.trend(
            dailyTotals: overviewDailyTotals,
            range: range,
            calendar: calendar,
            now: now()
        )
    }

    public var providerSplit: [(provider: ProviderID, tokens: Int)] {
        UsageAnalytics.providerSplit(
            snapshots: snapshots,
            range: range,
            calendar: calendar,
            now: now(),
            hiddenProviders: hiddenProviders
        )
    }

    /// Tokens in the selected range. D12: `overviewDelta` belongs beside this, never beside today.
    public var overviewRangedTotal: Int {
        UsageAnalytics.total(
            dailyTotals: overviewDailyTotals,
            range: range,
            calendar: calendar,
            now: now()
        )
    }

    /// Like for like: the last N complete days against the N before them. Today's part-day is
    /// in neither side (a part-day set against a full day always reads as a drop); `nil` for
    /// lifetime and custom ranges, or when any agent counted in those days is recorded only
    /// from partway through the earlier period (`UsageAnalytics.historiesCover`).
    public var overviewDelta: Double? {
        guard let days = UsageAnalytics.dayCount(for: range),
              let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now()))
        else { return nil }
        let totals = overviewDailyTotals
        let histories = visibleSnapshots.map { snapshot in
            Set(UsageAnalytics.normalizedDailyTotals(snapshot.dailyTotals ?? [:], calendar: calendar)
                .filter { $0.value > 0 }.keys)
        }
        let previousBounds = UsageAnalytics.dayBounds(.previousDays(days), calendar: calendar, today: yesterday)
        guard let previousStart = previousBounds.start,
              UsageAnalytics.historiesCover(histories, from: previousStart, to: yesterday) else { return nil }
        let previous = UsageAnalytics.filteredDailyTotals(
            totals, range: .previousDays(days), calendar: calendar, now: yesterday
        )
        guard !previous.isEmpty else { return nil }
        let current = UsageAnalytics.filteredDailyTotals(totals, range: .days(days), calendar: calendar, now: yesterday)
        return UsageAnalytics.delta(current: current.values.reduce(0, +), previous: previous.values.reduce(0, +))
    }

    /// Overview › Cost for the visible providers, priced with the Value tab's table.
    public var overviewCost: CostSummary {
        UsageAnalytics.costSummary(
            snapshots: visibleSnapshots, range: range,
            pricing: PricingEngine(table: PricingService.cachedTable()), calendar: calendar, now: now()
        )
    }

    /// The tightest eligible reading among visible providers (see `isEligibleReading`): the
    /// one definition behind the Overview quota hero, the menu-bar "Tightest quota" and the
    /// status-item percentage, so no two surfaces name a different number (D13).
    public var tightestAccountPressure: AccountPressureReading? {
        tightestAccountPeak?.reading
    }

    public var streak: (current: Int, longest: Int) {
        UsageAnalytics.streak(dailyTotals: rangedOverviewDailyTotals, calendar: calendar, now: now())
    }

    public var bestDay: (date: Date, tokens: Int)? {
        UsageAnalytics.bestDay(dailyTotals: rangedOverviewDailyTotals)
    }

    public var leastActiveDay: (date: Date, tokens: Int)? {
        UsageAnalytics.leastActiveDay(dailyTotals: rangedOverviewDailyTotals)
    }

    public var dailyAverage: Int? {
        UsageAnalytics.dailyAverage(dailyTotals: rangedOverviewDailyTotals)
    }

    public func trend(for id: ProviderID) -> [(date: Date, tokens: Int)] {
        guard let dailyTotals = snapshot(for: id)?.dailyTotals else { return [] }
        return UsageAnalytics.trend(dailyTotals: dailyTotals, range: range, calendar: calendar, now: now())
    }

    public func thisWeek(
        for id: ProviderID
    ) -> (peakDayWeekday: Int, peakDayTokens: Int, dailyAverage: Int, delta: Double?)? {
        guard let dailyTotals = snapshot(for: id)?.dailyTotals else { return nil }
        let current = UsageAnalytics.filteredDailyTotals(
            dailyTotals,
            range: .days(7),
            calendar: calendar,
            now: now()
        )
        guard let peak = UsageAnalytics.peakDay(dailyTotals: current, calendar: calendar),
              let average = UsageAnalytics.dailyAverage(dailyTotals: current) else {
            return nil
        }
        let currentTotal = current.values.reduce(0, +)
        let previousTotal = UsageAnalytics.previousTotal(
            dailyTotals: dailyTotals,
            range: .sevenDay,
            calendar: calendar,
            now: now()
        )
        return (
            peakDayWeekday: peak.weekday,
            peakDayTokens: peak.tokens,
            dailyAverage: average,
            delta: UsageAnalytics.delta(current: currentTotal, previous: previousTotal)
        )
    }

    public func heatmap(for id: ProviderID) -> [[Int?]]? {
        guard let hourlyTotals = snapshot(for: id)?.hourlyTotals else { return nil }
        return UsageAnalytics.heatmapMatrix(
            hourlyTotals: hourlyTotals,
            range: range,
            calendar: calendar,
            now: now()
        )
    }

    public func peakHour(for id: ProviderID) -> (hour: Int, tokens: Int)? {
        guard let hourlyTotals = snapshot(for: id)?.hourlyTotals else { return nil }
        return UsageAnalytics.peakHour(hourlyTotals: hourlyTotals, calendar: calendar)
    }

    private var overviewDailyTotals: [Date: Int] {
        UsageAnalytics.aggregateDailyTotals(
            snapshots: snapshots,
            hiddenProviders: hiddenProviders,
            calendar: calendar
        )
    }

    private var rangedOverviewDailyTotals: [Date: Int] {
        UsageAnalytics.filteredDailyTotals(
            overviewDailyTotals,
            range: UsageAnalytics.dailyRange(for: range),
            calendar: calendar,
            now: now()
        )
    }

    var hiddenProviders: Set<ProviderID> {
        Set(ProviderID.allCases.filter { providerID in
            burnDefaults.bool(forKey: "provider_hidden_\(providerID.rawValue)")
        })
    }

    private func installTimezoneHook() {
        guard timeZoneObserver == nil else { return }
        timeZoneObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSSystemTimeZoneDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.noteEffectiveTimezoneChange(.current)
                Task {
                    await self.syncEngine.updateCalendar(.current)
                    await self.refresh(afterSettingsChange: true)
                }
            }
        }
    }
}

/// The highest-used eligible window of one account (or of a single-account provider), with
/// what a surface needs to name it: provider, account, which window, and when it resets.
public struct AccountPressureReading: Equatable, Sendable {
    public let providerID: ProviderID
    /// The provider's display name ("Claude Code").
    public let providerName: String
    public let accountID: String
    /// The account's label ("account-1"); the provider's name when it has no accounts.
    public let accountLabel: String
    public let usedPercent: Double
    public let window: QuotaWindowType
    /// The window's own label when the provider gives one ("Claude and GPT Models").
    public let windowLabel: String?
    public let resetAt: Date?

    /// True when the provider has several accounts, so a surface should name this one.
    public var namesAccount: Bool { accountLabel != providerName }
}
