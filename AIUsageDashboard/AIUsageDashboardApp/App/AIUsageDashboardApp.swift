import SwiftUI
import AIUsageDashboardCore
import Sparkle
import UserNotifications

@main
struct AIUsageDashboardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var windowVisibility = WindowVisibilityMonitor()
    /// Observed here so the Go menu rebuilds when Back becomes available. Only that fact: the
    /// navigator itself changes on every tab switch (see `NavigationMenuState`).
    @ObservedObject private var menuState = NavigationMenuState.shared

    init() {
        UserDefaults.standard.register(defaults: CodexProvider.liveQuotaDefaults)
        UserDefaults.standard.register(defaults: ProviderMetadata.networkDefaultsOn)
        // Predictive quota warnings are on until turned off (§4 contract 4).
        UserDefaults.standard.register(defaults: [AlertSettings.predictiveWarningsKey: true])
        // Burn nudges are on until turned off (Abhay 2026-11-14; contract `BurnNudgePolicy`).
        UserDefaults.standard.register(defaults: [BurnNudgePolicy.enabledKey: true])
        #if DEBUG
        // Before any view reads a preference: the demo's fixed settings win for this run.
        if DemoFixture.isActive { DemoFixture.installDefaults() }
        #endif
        MorningBriefing.migratePreferences(in: .standard)
    }

    var body: some Scene {
        Window("Tokei", id: DashboardWindow.id) {
            DashboardView()
                .environmentObject(appDelegate.viewModel)
                .environment(appDelegate.burnBoard)
                // Its own window, not the app: an open popover does not wake the dashboard.
                .environment(\.dashboardVisible, windowVisibility.dashboardOnScreen)
                #if TOKEI_WIDGET_DEV
                .onOpenURL { appDelegate.handleWidgetURL($0) }
                #endif
        }
        .windowStyle(.titleBar)
        // Free-resize down to the DashboardView's 640×480 minimum (and up to
        // full-screen); the status strip reflows responsively so nothing clips.
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    AppDelegate.shared?.checkForUpdates()
                }
            }
            DashboardCommands(
                navigator: DashboardNavigator.shared,
                viewModel: appDelegate.viewModel,
                canGoBack: menuState.canGoBack
            )
        }

        #if DEBUG
        // Debug builds only: the popover's content in a plain window, so it can be captured
        // without clicking the status item (`-TokeiProofRoute popover`).
        Window("Menu bar popover", id: ProofRoute.popoverWindowID) {
            MenuBarView()
                .environmentObject(appDelegate.viewModel)
                .environment(appDelegate.burnBoard)
        }
        .windowResizability(.contentSize)
        #endif

        MenuBarExtra {
            MenuBarView()
                .environmentObject(appDelegate.viewModel)
                .environment(appDelegate.burnBoard)
                .environment(\.dashboardVisible, windowVisibility.isVisible)
        } label: {
            MenuBarLabel(model: appDelegate.menuBarLabelModel)
        }
        .menuBarExtraStyle(.window)
        // Settings live in-app (dashboard right pane via the sidebar SETTINGS entry),
        // not in a separate macOS Settings window.
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static weak var shared: AppDelegate?

    /// SwiftUI supplies its window action when the dashboard first mounts. A cold
    /// notification launch can arrive before then; retain that request until ready.
    var openDashboard: (() -> Void)? {
        didSet {
            if pendingNotificationOverview { showNotificationOverview() }
        }
    }
    private var pendingNotificationOverview = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        if response.actionIdentifier == MorningCommand.action,
           response.notification.request.identifier.hasPrefix("morning_") {
            let command = response.notification.request.content.userInfo[MorningCommand.commandKey] as? String
            let copied = await MainActor.run {
                MorningCommand.copy(action: MorningCommand.action, command: command, pasteboard: .general)
            }
            if copied {
                try? await UserNotificationCenterWrapper().add(request: NotificationRequest(
                    identifier: "route_command_copied", title: "Tokei", body: "Copied", sound: false
                ))
            }
            return
        }
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              NotificationDestination.destination(for: response.notification.request.identifier) == .overview
        else { return }
        await showNotificationOverview()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    private func showNotificationOverview() {
        guard let openDashboard else {
            pendingNotificationOverview = true
            return
        }
        pendingNotificationOverview = false
        DashboardNavigator.shared.showNotificationOverview(viewModel: viewModel)
        openDashboard()
        NSApp.activate(ignoringOtherApps: true)
    }

    #if TOKEI_WIDGET_DEV
    private let widgetPublisher = WidgetPublisher()
    #endif

    /// Owned here, not by a view: syncing starts when the app finishes launching, even
    /// when neither the dashboard window nor the menu-bar popover is ever shown (a hidden
    /// launch, e.g. `open -j` or a login item set to hide). Views only read it.
    let viewModel: DashboardViewModel = {
        #if DEBUG
        if DemoFixture.isActive { return DemoFixture.viewModel() }
        #endif
        return DashboardViewModel()
    }()
    /// The burn surfaces' model: follows `viewModel.burn` and holds the pending celebration.
    private(set) lazy var burnBoard = BurnBoard(viewModel: viewModel)
    /// The status item's label values, narrowed from `viewModel` (see `MenuBarLabelModel`).
    private(set) lazy var menuBarLabelModel = MenuBarLabelModel(viewModel: viewModel)

    // Feed URL + EdDSA key live in Info.plist (SUFeedURL/SUPublicEDKey); checks
    // are background-only unless an update exists or checkForUpdates() is called.
    private(set) lazy var updater = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )

    override init() {
        super.init()
        AppDelegate.shared = self
        #if TOKEI_WIDGET_DEV
        widgetPublisher.observe(viewModel)
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MenuBarLabel.trackStatusButtonLabel(menuBarLabelModel)
        let home = FileManager.default.homeDirectoryForCurrentUser
        // Only an isolated benchmark launch may close the window. An inherited probe
        // flag on an ordinary Release launch must leave normal startup intact.
        if PerformanceProbe.isEnabled,
           Bundle.main.bundleIdentifier?.hasPrefix("ai.padzy.tokei.perf.") == true,
           FileManager.default.fileExists(atPath: home.appendingPathComponent(".tokei-perf-home").path) {
            PerformanceProbe.emit("isolated", fields: ["home": home.path])
            Task { @MainActor in
                // Observe the first actual window, then close it: the CPU sample must
                // measure the ordinary menu-bar-only app, including its retained views.
                while let app = NSApp {
                    if let window = app.windows.first(where: { $0.isVisible && $0.frame.width > 300 }) {
                        PerformanceProbe.emit("first_window")
                        window.close()
                        PerformanceProbe.emit("window_closed")
                        break
                    }
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
            }
        } else {
            _ = updater // force-instantiate so Sparkle's scheduled background checks start
        }
        #if DEBUG
        // The demo data set replaces every real source (`DemoFixture.viewModel()`): no
        // first-run seed, no real saved store; the one sync reads only the demo providers.
        // `firstSyncFailed` uses a fresh temporary store and presents after that failed sync.
        if DemoFixture.isActive {
            Task {
                if UserDefaults.standard.string(forKey: "TokeiDemoStatus") == "offline" {
                    await viewModel.loadSavedSnapshots()
                    ProofRoute.apply(navigator: .shared, viewModel: viewModel)
                    await viewModel.refresh()
                } else {
                    await viewModel.refresh()
                    ProofRoute.apply(navigator: .shared, viewModel: viewModel)
                }
            }
            return
        }
        #endif
        // Order matters: the first-run seed treats "no usage store yet" as a fresh install,
        // and the first sync writes that store.
        AddAgentModel.seedOnFirstLaunchIfNeeded()
        // The last run's numbers go on screen first (a cold live sync reads every log and
        // took 66 s on 2026-10-28), labelled as saved until the live sync replaces them.
        Task {
            await viewModel.loadSavedSnapshots()
            #if DEBUG
            ProofRoute.apply(navigator: .shared, viewModel: viewModel)
            #endif
            viewModel.beginAutoSync()
            await viewModel.refresh()
            PerformanceProbe.emit("initial_refresh_complete")
        }
    }

    func checkForUpdates() {
        updater.checkForUpdates(nil)
    }

    #if TOKEI_WIDGET_DEV
    func handleWidgetURL(_ url: URL) {
        guard url.scheme == WidgetSnapshot.urlScheme else { return }
        switch url.host {
        case "setup": viewModel.showingSettings = true
        case "retry":
            guard !viewModel.isLoading else { return }
            Task { await viewModel.refresh() }
        default: break
        }
    }
    #endif
}
