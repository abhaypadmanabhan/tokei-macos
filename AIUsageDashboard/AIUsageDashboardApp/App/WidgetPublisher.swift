#if TOKEI_WIDGET_DEV
import AIUsageDashboardCore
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
        subscription = viewModel.$snapshots.map { _ in () }
            .merge(with: NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak viewModel] in
                guard let self, let viewModel else { return }
                self.scheduleWrite(viewModel)
            }
    }

    private func scheduleWrite(_ viewModel: DashboardViewModel) {
        let showingSaved = viewModel.showingSavedSnapshots
        guard showingSaved || viewModel.lastSyncedAt != nil else { return }
        let snapshots = viewModel.snapshots
        let hidden = Set(ProviderID.allCases.filter { ProviderVisibility.isHidden($0) })
        let date = Date()
        pendingWrite?.cancel()
        pendingWrite = Task { [writer] in
            await writer.publish(snapshots, hidden: hidden, showingSaved: showingSaved, now: date)
        }
    }

    private actor Writer {
        private let logger = Logger(subsystem: "ai.padzy.tokei.widgetdev", category: "WidgetUsage")
        private var previous: WidgetSnapshot?

        func publish(_ snapshots: [ProviderSnapshot], hidden: Set<ProviderID>, showingSaved: Bool, now: Date) {
            guard !Task.isCancelled else { return }
            guard let url = WidgetSnapshot.cacheURL else {
                logger.error("Could not open the widget app group")
                return
            }
            let last = previous ?? WidgetSnapshot.read(from: url)
            let reading = WidgetSnapshot.make(
                from: snapshots, hidden: hidden, previous: last, showingSaved: showingSaved, now: now
            )
            guard !Task.isCancelled, reading != last else { return }
            do {
                try reading.write(to: url)
                previous = reading
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.kind)
            } catch {
                logger.error("Widget snapshot write failed: \(error.localizedDescription, privacy: .private)")
            }
        }
    }
}
#endif
