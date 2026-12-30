import Foundation
import Observation
import ServiceManagement

/// Only explicit Settings actions may change the login item.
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
    private let service: any LoginItemServicing

    public init(service: any LoginItemServicing) {
        self.service = service
        status = service.status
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
        // Every demo Settings session is isolated from the Mac's real login item.
        if ["demo", "empty"].contains(store.string(forKey: "TokeiProofFixture") ?? "") {
            let value = store.string(forKey: "TokeiProofLoginItem") ?? "off"
            return LoginItemModel(service: DemoLoginItemService(value: value))
        }
        #endif
        return LoginItemModel(service: SystemLoginItemService())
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
