import Combine
import Foundation
import Observation
import AIUsageDashboardCore

/// Exactly what the status-item label shows, and nothing else.
///
/// Why it exists (WP-C AC 6, measured 2026-11-14): the label used to hold the whole
/// `DashboardViewModel`, an `ObservableObject`, so every `@Published` write anywhere (a tab
/// switch's `showingSettings = false`, each sync's loading flags) re-rendered it, and on this
/// macOS every label render makes `NSStatusItem` redraw its replicant snapshot on the main
/// thread. In a Time Profiler pass over tab switching that redraw was the largest block inside
/// the main-thread stalls. This model re-derives the label's values after each view model
/// change and assigns only the ones that differ, so the label (and the status item) redraw only
/// when what it shows changes.
@MainActor
@Observable
final class MenuBarLabelModel {
    private(set) var todayTotal = 0
    private(set) var todayIsUnknown = false
    private(set) var tightestPercent: Double?
    /// Only derived while the menu bar shows the lifetime total.
    private(set) var lifetimeTokens: Int?
    private(set) var isLoading = false
    private(set) var hasWaste = false
    private(set) var spokenLabel = MenuBarLabelModel.spokenLabel(for: nil)

    @ObservationIgnored private weak var viewModel: DashboardViewModel?
    @ObservationIgnored private var subscriptions = Set<AnyCancellable>()

    init(viewModel: DashboardViewModel) {
        self.viewModel = viewModel
        refresh()
        // `objectWillChange` fires before the write lands; hop one turn of the main queue so
        // the derived values read the new state.
        viewModel.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
            .store(in: &subscriptions)
        // Hidden agents and the display mode live in UserDefaults.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
            .store(in: &subscriptions)
        // A stalled sync must not leave an old quota sentence current forever.
        // Equal values below never redraw the status item on a clock tick.
        Timer.publish(every: PopoverFreshness.clockInterval, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] now in MainActor.assumeIsolated { self?.refresh(now: now) } }
            .store(in: &subscriptions)
    }

    func refresh(now: Date = Date()) {
        guard let viewModel else { return }
        update(\.todayTotal, viewModel.menuBarTodayTotal)
        update(\.todayIsUnknown, viewModel.todayIsUnknown)
        let tightest = viewModel.tightestAccountPressure
        update(\.tightestPercent, tightest?.usedPercent)
        let freshness = PopoverFreshness(viewModel: viewModel, now: now,
            lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
            refreshingAfterUpdate: false, completedAt: nil)
        let excluded = viewModel.routingExcludedProviders.union(
            ProviderID.allCases.filter { ProviderVisibility.isHidden($0) })
        let waste = !viewModel.showingSavedSnapshots
            && (UserDefaults.standard.object(forKey: MorningBriefing.enabledKey) as? Bool ?? true)
            && !MorningBriefing.candidates(snapshots: viewModel.snapshots, now: now,
                                          excludedProviders: excluded).isEmpty
        update(\.hasWaste, waste)
        let sentence = Self.spokenLabel(for: tightest, isStale: freshness.isStale, now: now)
        update(\.spokenLabel, sentence + (waste ? ", a paid plan is going to waste today" : ""))
        update(\.isLoading, viewModel.isLoading)
        let storedMode = UserDefaults.standard.string(forKey: MenuBarDisplayMode.storageKey) ?? ""
        let mode = MenuBarDisplayMode(rawValue: storedMode)
        if mode == .lifetime {
            let hidden = Set(ProviderID.allCases.filter { ProviderVisibility.isHidden($0) })
            update(\.lifetimeTokens, MaxxerMath.lifetimeTotal(in: viewModel.snapshots, hiddenProviders: hidden)?.tokens)
        } else {
            update(\.lifetimeTokens, nil)
        }
    }

    /// The status item reveals only the quota sentence, never account labels or local totals.
    static func spokenLabel(for reading: AccountPressureReading?, isStale: Bool = false, now: Date = Date()) -> String {
        guard let reading else { return "Tokei, no live quota reading yet" }
        guard !isStale else { return "Tokei, no current reading" }
        let window = RouteSuggestion.windowName(type: reading.window, label: reading.windowLabel)
        let name = (reading.windowLabel ?? "").isEmpty ? window.lowercased() : window
        let reset = reading.resetAt.map { ", resets in \(PaceCopy.lead($0.timeIntervalSince(now)))" } ?? ""
        return "Tokei, \(RouteSuggestion.percent(reading.usedPercent)) of \(reading.providerName) "
            + "\(name) window used\(reset)"
    }

    /// Assigns only a changed value: an `@Observable` write notifies even when equal.
    private func update<Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<MenuBarLabelModel, Value>, _ value: Value
    ) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }
}
