import Foundation
import Observation
import ServiceManagement

/// Only explicit Settings or popover button actions may change the login item.
@MainActor
public protocol LoginItemServicing {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    func openSettings()
}

@MainActor
@Observable
public final class LoginItemModel {
    public enum BriefingWarning: Equatable {
        case notificationsBlocked, loginDisabled, loginApproval
    }

    public private(set) var status: SMAppService.Status
    public private(set) var failure: String?
    public nonisolated static let popoverAnsweredKey = "briefingLoginOfferAnswered"
    public private(set) var popoverAnswered: Bool
    private let service: any LoginItemServicing
    private let store: UserDefaults

    public init(service: any LoginItemServicing, store: UserDefaults = .standard) {
        self.service = service
        self.store = store
        status = service.status
        popoverAnswered = store.bool(forKey: Self.popoverAnsweredKey)
    }

    public func showsPopoverOffer(
        snapshots: [ProviderSnapshot], briefingEnabled: Bool, alertsEnabled: Bool,
        notificationsDenied: Bool, wasteLinePresent: Bool
    ) -> Bool {
        guard !popoverAnswered, !wasteLinePresent,
              briefingWarning(briefingEnabled: briefingEnabled, alertsEnabled: alertsEnabled,
                              notificationsDenied: notificationsDenied) == .loginDisabled else { return false }
        return snapshots.contains { snapshot in
            let accounts = snapshot.accounts ?? []
            let windows = accounts.isEmpty ? snapshot.quotaWindows : accounts.flatMap(\.quotaWindows)
            return windows.contains { RoutePlan.isPlanWindow($0) && UtilizationEngine.usedPercent(from: $0) != nil }
        }
    }

    public func answerPopoverOffer(enable: Bool) {
        popoverAnswered = true
        #if DEBUG
        if ["demo", "empty"].contains(store.string(forKey: "TokeiProofFixture") ?? "") {
            // Demo clicks must never change the real one-time answer.
            var arguments = store.volatileDomain(forName: UserDefaults.argumentDomain)
            arguments[Self.popoverAnsweredKey] = true
            store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        } else {
            store.set(true, forKey: Self.popoverAnsweredKey)
        }
        #else
        store.set(true, forKey: Self.popoverAnsweredKey)
        #endif
        if enable { setEnabled(true) }
    }

    public var isOn: Bool { status == .enabled || status == .requiresApproval }

    public func refresh() { status = service.status }

    public func setEnabled(_ enabled: Bool) {
        do {
            if enabled { try service.register() } else { try service.unregister() }
            failure = nil
        } catch {
            failure = "macOS did not change it: \(error.localizedDescription). Nothing else was changed."
        }
        refresh()
    }

    public func openSettings() { service.openSettings() }

    public func briefingWarning(
        briefingEnabled: Bool, alertsEnabled: Bool, notificationsDenied: Bool
    ) -> BriefingWarning? {
        if notificationsDenied { return .notificationsBlocked }
        guard briefingEnabled, alertsEnabled else { return nil }
        switch status {
        case .enabled: return nil
        case .requiresApproval: return .loginApproval
        default: return .loginDisabled
        }
    }

    public static func live(store: UserDefaults = .standard) -> LoginItemModel {
        #if DEBUG
        // Every demo session is isolated from the Mac's real login item.
        if ["demo", "empty"].contains(store.string(forKey: "TokeiProofFixture") ?? "") {
            let value = store.string(forKey: "TokeiProofLoginItem") ?? "off"
            return LoginItemModel(service: DemoLoginItemService(value: value), store: store)
        }
        #endif
        return LoginItemModel(service: SystemLoginItemService(), store: store)
    }
}

@MainActor
private struct SystemLoginItemService: LoginItemServicing {
    var status: SMAppService.Status { SMAppService.mainApp.status }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}

#if DEBUG
@MainActor
private final class DemoLoginItemService: LoginItemServicing {
    var status: SMAppService.Status
    private let fails: Bool

    init(value: String) {
        status = value == "on" ? .enabled : value == "approval" ? .requiresApproval : .notRegistered
        fails = value == "failure"
    }

    func register() throws {
        if fails { throw CocoaError(.featureUnsupported) }
        status = .enabled
    }

    func unregister() throws { status = .notRegistered }
    func openSettings() {} // Proof never opens a macOS permission surface.
}
#endif
