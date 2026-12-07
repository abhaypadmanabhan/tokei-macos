#if TOKEI_WIDGET_DEV
import AIUsageDashboardCore
import AppKit
import Combine
import Foundation
import OSLog
import WidgetKit

@MainActor
final class WidgetPublisher {
    private let writer = Writer()
    private var subscription: AnyCancellable?
    private var pendingWrite: Task<Void, Never>?

    func observe(_ viewModel: DashboardViewModel) {
        guard let url = WidgetSnapshot.cacheURL else { return }
        #if DEBUG
        if WidgetSnapshot.proofSnapshot(now: Date()) != nil {
            // Publish before a sync can finish, even for empty, and keep ordinary refreshes
            // from replacing the chosen state while WidgetKit captures it.
            pendingWrite = Task { [writer] in
                await writer.publish(
                    [], hidden: [], showingSaved: false, appIsActive: false, to: url, forceReload: true
                )
            }
            return
        }
        #endif
        subscription = viewModel.$snapshots.map { _ in () }
            .merge(with: NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak viewModel] in
                guard let self, let viewModel else { return }
                self.scheduleWrite(viewModel, to: url)
            }
    }

    private func scheduleWrite(_ viewModel: DashboardViewModel, to url: URL) {
        let showingSaved = viewModel.showingSavedSnapshots
        guard showingSaved || viewModel.lastSyncedAt != nil else { return }
        let snapshots = viewModel.snapshots
        let hidden = Set(ProviderID.allCases.filter { ProviderVisibility.isHidden($0) })
        let appIsActive = NSApplication.shared.isActive
        pendingWrite?.cancel()
        pendingWrite = Task { [writer] in
            await writer.publish(
                snapshots, hidden: hidden, showingSaved: showingSaved, appIsActive: appIsActive, to: url
            )
        }
    }

    private actor Writer {
        private let logger = Logger(subsystem: "ai.padzy.tokei", category: "WidgetUsage")
        private var previous: WidgetSnapshot?

        func publish(
            _ snapshots: [ProviderSnapshot], hidden: Set<ProviderID>, showingSaved: Bool,
            appIsActive: Bool, to url: URL, forceReload: Bool = false
        ) {
            guard !Task.isCancelled else { return }
            let last = previous ?? WidgetSnapshot.read(from: url)
            let reading = WidgetSnapshot.make(
                from: snapshots, hidden: hidden, previous: last, showingSaved: showingSaved, now: Date()
            )
            guard !Task.isCancelled, forceReload || reading != last else { return }
            do {
                try reading.write(to: url)
                previous = reading
                if forceReload {
                    WidgetCenter.shared.reloadAllTimelines()
                } else if appIsActive || reading.needsImmediateReload(after: last) {
                    WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.kind)
                }
            } catch {
                logger.error("Widget snapshot write failed: \(error.localizedDescription, privacy: .private)")
            }
        }
    }
}
#endif
