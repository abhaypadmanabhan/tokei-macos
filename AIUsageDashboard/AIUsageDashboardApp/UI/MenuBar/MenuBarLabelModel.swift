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
    /// What VoiceOver says for the status item: whose window the bars fill by, then the
    /// number the item shows, never a bare number (#97).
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
    }

    func refresh() {
        guard let viewModel else { return }
        update(\.todayTotal, viewModel.menuBarTodayTotal)
        update(\.todayIsUnknown, viewModel.todayIsUnknown)
        let tightest = viewModel.tightestAccountPressure
        update(\.tightestPercent, tightest?.usedPercent)
        update(\.isLoading, viewModel.isLoading)
        let mode = MenuBarDisplayMode(rawValue: UserDefaults.standard.string(forKey: MenuBarDisplayMode.storageKey) ?? "")
        if mode == .lifetime {
            let hidden = Set(ProviderID.allCases.filter { ProviderVisibility.isHidden($0) })
            update(\.lifetimeTokens, MaxxerMath.lifetimeTotal(in: viewModel.snapshots, hiddenProviders: hidden)?.tokens)
        } else {
            update(\.lifetimeTokens, nil)
        }
        let metric = Self.spokenMetric(
            mode ?? .todayTokens, today: todayTotal, todayIsUnknown: todayIsUnknown, lifetime: lifetimeTokens
        )
        update(\.spokenLabel, Self.spokenLabel(for: tightest) + (metric.map { ", \($0)" } ?? ""))
    }

    /// The number the item shows, in words, so the sentence keeps it (#97). Nil when the
    /// item shows only the mark, or the quota percent the sentence already says.
    static func spokenMetric(_ mode: MenuBarDisplayMode, today: Int, todayIsUnknown: Bool, lifetime: Int?) -> String? {
        switch mode {
        case .iconOnly, .tightestPercent: return nil
        case .todayTokens:
            return todayIsUnknown ? "today's tokens not known yet" : "\(TokenFormatter.format(today)) tokens today"
        case .lifetime:
            return lifetime.map { "\(TokenFormatter.format($0)) tokens all time" } ?? "no all-time total yet"
        }
    }

    /// "Tokei, 71% of Claude Code weekly window used": the same reading the bars fill by
    /// (`tightestAccountPressure`), named with its owner and window. No reading: says so.
    static func spokenLabel(for reading: AccountPressureReading?) -> String {
        guard let reading else { return "Tokei, no live quota reading yet" }
        let owner = reading.namesAccount ? "\(reading.providerName) \(reading.accountLabel)" : reading.providerName
        let hasOwnLabel = !(reading.windowLabel ?? "").isEmpty
        let window = RouteSuggestion.windowName(type: reading.window, label: reading.windowLabel)
        return "Tokei, \(RouteSuggestion.percent(reading.usedPercent)) of \(owner) "
            + "\(hasOwnLabel ? window : window.lowercased()) window used"
    }

    /// Assigns only a changed value: an `@Observable` write notifies even when equal.
    private func update<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<MenuBarLabelModel, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }
}
