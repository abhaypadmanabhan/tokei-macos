import Foundation
import AppKit
import Network

public actor SyncEngine {
    public static let shared = SyncEngine()

    private let registry: ProviderRegistry
    private let upgradeState: ParseCacheUpgradeState?
    private let store: UsageStore
    private let quotaSeriesStore: QuotaSeriesStore
    private let agentSnapshotWriter: AgentSnapshotWriter
    private let watcher: FileWatcher
    private let evaluateThresholds: (@Sendable ([ProviderSnapshot]) async -> Void)?
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let isLowPowerModeEnabled: @Sendable () -> Bool
    private var periodicSyncTask: Task<Void, Never>?
    private var refreshTask: Task<[ProviderSnapshot], Never>?
    private var pendingFullRefresh = false
    private var pendingUserRefresh = false
    private var pendingRefreshProviders: Set<ProviderID> = []
    private let now: @Sendable () -> Date
    private let isVisible: @Sendable () async -> Bool
    private var visible = true
    private var visibilityTask: Task<Void, Never>?
    private var fileRefreshTask: Task<Void, Never>?
    private var pendingFileProviders: Set<ProviderID> = []
    private var pendingFileRescan = false
    private var lastFileRefresh: [ProviderID: Date] = [:]
    private var lastFullFileRefresh: Date?
    private var lastRefreshAt: [ProviderID: Date] = [:]
    private var autoSyncTask: Task<Void, Never>?
    private var updatesContinuation: AsyncStream<[ProviderSnapshot]>.Continuation?
    /// Keep each provider's reading for targeted refreshes. Publish only the shared pool's selected reading.
    private var lastProviderSnapshots: [ProviderSnapshot]?
    private var lastBurn: BurnSnapshot?

    public let updates: AsyncStream<[ProviderSnapshot]>

    public init(
        registry: ProviderRegistry = .default(),
        store: UsageStore = .shared,
        quotaSeriesStore: QuotaSeriesStore = .shared,
        agentSnapshotWriter: AgentSnapshotWriter = .shared,
        watcher: FileWatcher = .shared,
        evaluateThresholds: (@Sendable ([ProviderSnapshot]) async -> Void)? = nil,
        upgradeState: ParseCacheUpgradeState? = nil,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        },
        isLowPowerModeEnabled: @escaping @Sendable () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
        now: @escaping @Sendable () -> Date = { Date() },
        isVisible: @escaping @Sendable () async -> Bool = {
            await MainActor.run { NSApplication.shared.occlusionState.contains(.visible) }
        }
    ) {
        self.registry = registry
        self.upgradeState = upgradeState
        self.store = store
        self.quotaSeriesStore = quotaSeriesStore
        self.agentSnapshotWriter = agentSnapshotWriter
        self.watcher = watcher
        self.sleep = sleep
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.evaluateThresholds = evaluateThresholds
        self.now = now
        self.isVisible = isVisible
        var continuation: AsyncStream<[ProviderSnapshot]>.Continuation!
        self.updates = AsyncStream { cont in
            continuation = cont
        }
        self.updatesContinuation = continuation
    }

    /// D9: forward a timezone change to every provider that caches calendar-bucketed
    /// data, so the next refresh rebuilds day buckets from original timestamps.
    public func updateCalendar(_ calendar: Calendar) async {
        for provider in registry.providers {
            if let aware = provider as? CalendarAwareProvider {
                await aware.updateCalendar(calendar)
            }
        }
    }

    public func refreshAll() async -> [ProviderSnapshot] {
        await refresh(providers: nil)
    }

    public func refreshFromUser() async -> [ProviderSnapshot] {
        await refresh(providers: nil, userInitiated: true)
    }

    func refresh(providers: Set<ProviderID>?, userInitiated: Bool = false) async -> [ProviderSnapshot] {
        pendingUserRefresh = pendingUserRefresh || userInitiated
        if let providers { pendingRefreshProviders.formUnion(providers) }
        else { pendingFullRefresh = true }
        if let refreshTask {
            return await refreshTask.value
        }
        let task = Task {
            var snapshots: [ProviderSnapshot]
            repeat {
                let providers = self.pendingFullRefresh ? nil : self.pendingRefreshProviders
                let userInitiated = self.pendingUserRefresh
                self.pendingFullRefresh = false
                self.pendingUserRefresh = false
                self.pendingRefreshProviders.removeAll()
                snapshots = await self.performRefresh(providers: providers, userInitiated: userInitiated)
            } while self.pendingFullRefresh || !self.pendingRefreshProviders.isEmpty
            // Clear before publishing completion so a later caller starts a new run.
            self.refreshTask = nil
            return snapshots
        }
        refreshTask = task
        return await task.value
    }

    /// The main-actor boundary lets defer clear the observed upgrade flag before
    /// callers resume, including provider failures or a later early return.
    @MainActor
    private func performRefresh(providers: Set<ProviderID>?, userInitiated: Bool) async -> [ProviderSnapshot] {
        defer { (upgradeState ?? .shared).finish() }
        return await collectRefresh(providers: providers, userInitiated: userInitiated)
    }

    private func collectRefresh(providers: Set<ProviderID>?, userInitiated: Bool) async -> [ProviderSnapshot] {
        let wasOnline = evaluateThresholds == nil ? await Self.hasNetworkPath() : false
        await watcher.refreshWatchPaths()
        var refreshed = await registry.snapshots(for: providers, userInitiated: userInitiated)
        let refreshedAt = now()
        for snapshot in refreshed { lastRefreshAt[snapshot.providerID] = refreshedAt }
        let needsPrevious = providers != nil || refreshed.contains(where: SyncErrorCarryForward.isFailure)
        var previous: [ProviderSnapshot] = []
        if needsPrevious {
            if let lastProviderSnapshots { previous = lastProviderSnapshots }
            else { previous = await store.allSnapshots() }
            // A provider that threw keeps its last numbers instead of publishing nothing.
            refreshed = SyncErrorCarryForward.merge(refreshed: refreshed, previous: previous, now: refreshedAt)
        }
        var snapshots = refreshed
        if providers != nil {
            let changed = Set(refreshed.map(\.providerID))
            snapshots += previous.filter { !changed.contains($0.providerID) }
        }
        snapshots.sort { $0.providerID.rawValue < $1.providerID.rawValue }
        // One pool read by two providers (SuperGrok via Grok and Cursor Super) counts once.
        await store.save(snapshots: snapshots)
        let published = SharedQuotaPool.deduplicated(snapshots, now: refreshedAt)
        await quotaSeriesStore.append(from: published)
        await evaluateNotifications(published, wasOnline: wasOnline)
        updatesContinuation?.yield(published)
        // Last: nothing in-process reads this back (only the external `tokei` CLI/MCP
        // helper does), so it shouldn't gate notification delivery or the UI-facing yield.
        lastProviderSnapshots = snapshots
        await publishAgentSnapshot(published, burn: lastBurn)
        return published
    }

    /// Hands the view model's freshly evaluated live burn state to the agent snapshot.
    /// Saved (preview) evaluations are never published.
    public func publishBurn(_ burn: BurnSnapshot) async {
        lastBurn = burn
        guard let lastProviderSnapshots else { return }
        let published = SharedQuotaPool.deduplicated(lastProviderSnapshots, now: now())
        await publishAgentSnapshot(published, burn: burn)
    }

    /// Rewrites the helper snapshot immediately without fetching provider accounts.
    public func publishRoutingPreferences() async {
        guard let lastProviderSnapshots else { return }
        let published = SharedQuotaPool.deduplicated(lastProviderSnapshots, now: now())
        await publishAgentSnapshot(published, burn: lastBurn)
    }

    public func startAutoSync() {
        guard autoSyncTask == nil else { return }
        autoSyncTask = Task { [weak self, watcher] in
            let stream = await watcher.events
            guard !Task.isCancelled else { return }
            await watcher.start()
            if let self { await self.visibilityChanged(await self.isVisible()) }
            for await event in stream {
                guard !Task.isCancelled else { break }
                guard let self else { break }
                await self.handleFileEvent(event)
            }
        }
        visibilityTask = Task { [weak self, isVisible] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didChangeOcclusionStateNotification) {
                guard !Task.isCancelled else { break }
                guard let self else { break }
                await self.visibilityChanged(await isVisible())
            }
        }
        periodicSyncTask = Task { [weak self, sleep, isLowPowerModeEnabled] in
            while !Task.isCancelled {
                do { try await sleep(isLowPowerModeEnabled() ? 1800 : 300) } catch { break }
                guard !Task.isCancelled else { break }
                guard let self else { break }
                _ = await self.refreshAll()
            }
        }
    }

    func handleFileEvent(_ event: FileWatcher.Event) async {
        if let providers = await watcher.affectedProviders(for: event) {
            pendingFileProviders.formUnion(providers)
        } else { pendingFileRescan = true }
        await drainFileEvents()
    }

    func visibilityChanged(_ isVisible: Bool) async {
        let becameVisible = isVisible && !visible
        visible = isVisible
        if visible {
            // A continuous writer may still be inside the watcher's ten-second batch.
            await watcher.flushPendingEvents()
            await drainFileEvents()
            if becameVisible {
                let date = now()
                let stale = Set(registry.providers.map(\.id).filter {
                    date.timeIntervalSince(lastRefreshAt[$0] ?? .distantPast) > 15
                })
                if !stale.isEmpty { _ = await refresh(providers: stale) }
            }
        }
    }

    private func drainFileEvents() async {
        fileRefreshTask?.cancel()
        fileRefreshTask = nil
        let date = now()
        if pendingFileRescan {
            let last = max(lastFullFileRefresh ?? .distantPast, lastFileRefresh.values.max() ?? .distantPast)
            let delay = visible ? 0 : max(0, 15 - date.timeIntervalSince(last))
            if delay > 0 { scheduleFileRefresh(after: delay); return }
            pendingFileRescan = false
            pendingFileProviders.removeAll()
            lastFullFileRefresh = date
            for provider in registry.providers { lastFileRefresh[provider.id] = date }
            _ = await refreshAll()
        } else {
            let ready = pendingFileProviders.filter {
                visible || date.timeIntervalSince(lastFileRefresh[$0] ?? .distantPast) >= 15
            }
            pendingFileProviders.subtract(ready)
            for provider in ready { lastFileRefresh[provider] = date }
            if !ready.isEmpty { _ = await refresh(providers: ready) }
        }
        if !pendingFileProviders.isEmpty {
            let next = pendingFileProviders.map {
                max(0, 15 - now().timeIntervalSince(lastFileRefresh[$0] ?? .distantPast))
            }.min() ?? 15
            scheduleFileRefresh(after: next)
        }
    }

    private func scheduleFileRefresh(after interval: TimeInterval) {
        fileRefreshTask?.cancel()
        fileRefreshTask = Task { [weak self, sleep] in
            do { try await sleep(interval) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.scheduledFileRefresh()
        }
    }

    private func scheduledFileRefresh() async {
        fileRefreshTask = nil
        await drainFileEvents()
    }

    public func stopAutoSync() {
        autoSyncTask?.cancel()
        autoSyncTask = nil
        periodicSyncTask?.cancel()
        periodicSyncTask = nil
        visibilityTask?.cancel()
        visibilityTask = nil
        fileRefreshTask?.cancel()
        fileRefreshTask = nil
        pendingFileProviders.removeAll()
        pendingFileRescan = false
        Task {
            await watcher.stop()
        }
    }
}

extension SyncEngine {
    private func evaluateNotifications(_ snapshots: [ProviderSnapshot], wasOnline: Bool) async {
        if let evaluateThresholds {
            await evaluateThresholds(snapshots)
        } else {
            let stillOnline = await Self.hasNetworkPath()
            await NotificationEngine.shared.evaluateThresholds(
                for: snapshots, samples: quotaSeriesStore.allSamples(), refreshWasOnline: wasOnline && stillOnline)
        }
    }

    /// Await the first OS reading instead of the monitor's uninitialized currentPath.
    /// Sampling both ends prevents an offline wake from counting after reconnecting.
    private nonisolated static func hasNetworkPath() async -> Bool {
        let monitor = NWPathMonitor()
        defer { monitor.cancel() }
        for await path in monitor { return path.status == .satisfied }
        return false
    }

    private func publishAgentSnapshot(_ snapshots: [ProviderSnapshot], burn: BurnSnapshot?) async {
        let timestamp = now()
        let samples = await quotaSeriesStore.allSamples(since: timestamp.addingTimeInterval(-PaidCapacityUsed.lookback))
        await agentSnapshotWriter.write(from: snapshots, generatedAt: timestamp, burn: burn, quotaSamples: samples)
    }
}
