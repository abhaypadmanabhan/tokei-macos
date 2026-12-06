import SwiftUI
import AppKit
import AIUsageDashboardCore

/// The system menu-bar item's label (the always-visible status content), driven
/// by `MenuBarDisplayMode` (#40 space-efficient item, #38 tightest-% mode).
///
/// Deliberately renders ONE aggregate value — never a per-provider list — so the
/// item stays a fixed, compact width whether one agent or six are connected
/// (graceful degradation). Numerics use monospaced digits at the native menu-bar
/// size.
///
/// The mark is the DYNAMIC `TokeiStatusIcon`: the logo's four meter bars fill
/// with the tightest window's burn and shift ink → accent as the limit nears
/// (template while monochrome so it adapts to the bar; colored once the accent
/// IS the state). While a sync is in flight a small circular spinner trails the
/// value (static frame under Reduce Motion).
struct MenuBarLabel: View {
    /// Narrow on purpose: see `MenuBarLabelModel` (a label render redraws the status item).
    let model: MenuBarLabelModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage(MenuBarDisplayMode.storageKey)
    private var rawMode = MenuBarDisplayMode.todayTokens.rawValue

    /// One spinner frame every 0.15 s — the cadence the ring was tuned at.
    private static let spinnerTick: TimeInterval = 0.15

    /// Current spinner frame. Advanced by `spinnerLoop` ONLY while a sync is in
    /// flight; a plain `Image` reads it. Deliberately NOT a `TimelineView`: this
    /// view is a `MenuBarExtra` label, which SwiftUI snapshots into the status
    /// item — a `TimelineView`'s self-driving clock breaks that render and the
    /// item never appears. A `@State`-backed `Image` (the pattern shipped 0.4.0)
    /// renders reliably; the async loop just gives us the battery win of no
    /// ticking source at idle.
    @State private var spinnerPhase = 0

    private var mode: MenuBarDisplayMode {
        MenuBarDisplayMode(rawValue: rawMode) ?? .todayTokens
    }

    /// The constraining reading across every provider — what the bars fill by.
    private var tightestPercent: Double? { model.tightestPercent }

    private var mark: some View {
        Image(nsImage: TokeiStatusIcon.image(percent: tightestPercent))
    }

    @ViewBuilder
    private var syncSpinner: some View {
        if model.isLoading {
            Image(nsImage: TokeiStatusIcon.spinnerImage(phase: reduceMotion ? 0 : spinnerPhase))
                .accessibilityLabel("Syncing")
        }
    }

    /// Ticks the spinner while `isLoading`, then stops. Bound via `.task(id:)` to
    /// `isLoading`, so the loop is created when a sync starts and cancelled the
    /// instant it ends — nothing wakes the main runloop at idle (the 0.4.0
    /// `Timer.publish(…).autoconnect()` ran ~6.6×/s for the whole app lifetime).
    private func spinnerLoop() async {
        guard model.isLoading, !reduceMotion else { return }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(Self.spinnerTick * 1_000_000_000))
            if Task.isCancelled { break }
            spinnerPhase = (spinnerPhase + 1) % TokeiStatusIcon.spinnerPhases
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            mark

            switch mode {
            case .iconOnly:
                EmptyView()

            case .todayTokens:
                if model.todayIsUnknown {
                    // Saved numbers from an earlier day: their "today" is not today.
                    Text("—")
                } else {
                    Text(TokenFormatter.format(model.todayTotal))
                        .monospacedDigit()
                        .rollingNumber(Double(model.todayTotal), reduceMotion: reduceMotion)
                }

            case .tightestPercent:
                if let tightestPercent {
                    Text("\(Int(round(tightestPercent)))%")
                        .monospacedDigit()
                        .rollingNumber(tightestPercent, reduceMotion: reduceMotion)
                } else {
                    // No live quota anywhere yet — honest placeholder, never a "0%".
                    Text("—")
                }

            case .lifetime:
                if let lifetimeTokens = model.lifetimeTokens {
                    // Still ONE aggregate value: `TokenFormatter` caps it at a
                    // "1.2B"-shaped string, so the item's width stays fixed.
                    Text(TokenFormatter.format(lifetimeTokens))
                        .monospacedDigit()
                        .rollingNumber(Double(lifetimeTokens), reduceMotion: reduceMotion)
                } else {
                    // No provider reports a lifetime figure or keeps daily logs.
                    Text("—")
                }
            }

            syncSpinner
        }
        // One element, read as a sentence: the visible value alone ("71%", "1.2M") says
        // nothing about whose window it is (#97).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(model))
        .task(id: model.isLoading) {
            await spinnerLoop()
        }
    }

    private static func spoken(_ model: MenuBarLabelModel) -> String {
        model.isLoading ? model.spokenLabel + ", syncing" : model.spokenLabel
    }

    /// The modifiers on the label do not reach the status item's AppKit button, which is
    /// what VoiceOver reads (the self-test found only "15.92M" there), and the label's own
    /// tasks do not run inside the status item. So the app keeps the button's label on the
    /// model's sentence from launch: call once.
    @MainActor
    static func trackStatusButtonLabel(_ model: MenuBarLabelModel) {
        _ = withObservationTracking { spoken(model) } onChange: {
            Task { @MainActor in trackStatusButtonLabel(model) }
        }
        labelTask?.cancel()
        labelTask = Task { await labelStatusButtons(model) }
    }

    /// The one pending labelling pass; a newer change replaces it.
    @MainActor private static var labelTask: Task<Void, Never>?

    /// Sets the sentence on this app's status bar button. Tokei has one status item; its
    /// button lives in an `NSStatusBarWindow`, which only this process's windows list holds.
    /// At launch the label renders before the button exists, so it waits for it (up to 6 s).
    /// The sentence is read when the button is found, never captured earlier, so a pass that
    /// wakes late cannot put back an older reading.
    @MainActor
    static func labelStatusButtons(_ model: MenuBarLabelModel) async {
        for _ in 0..<20 {
            if Task.isCancelled { return }
            let found = statusBarButtons()
            // The button ignores its own label setter; its cell's label becomes AXTitle.
            found.forEach { $0.cell?.setAccessibilityLabel(spoken(model)) }
            if !found.isEmpty { return }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    /// This process's status bar buttons (Tokei has one).
    @MainActor
    static func statusBarButtons() -> [NSStatusBarButton] {
        func buttons(in view: NSView) -> [NSStatusBarButton] {
            ([view as? NSStatusBarButton].compactMap { $0 }) + view.subviews.flatMap(buttons(in:))
        }
        return NSApp.windows
            .filter { $0.className == "NSStatusBarWindow" }
            .compactMap(\.contentView)
            .flatMap(buttons(in:))
    }
}
