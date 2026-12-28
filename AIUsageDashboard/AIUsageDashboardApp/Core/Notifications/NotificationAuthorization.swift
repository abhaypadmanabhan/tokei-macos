import Foundation
import Observation
import UserNotifications

/// Reading Settings cannot request permission or change the user's notification choices.
public protocol NotificationAuthorizationReading: Sendable {
    func authorizationStatus() async -> UNAuthorizationStatus
}

@MainActor
@Observable
public final class NotificationAuthorizationModel {
    public private(set) var isDenied = false
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.notifications")!
    private let center: any NotificationAuthorizationReading
    private var refreshID = 0

    public init(center: any NotificationAuthorizationReading) {
        self.center = center
    }

    public func refresh() async {
        refreshID += 1
        let currentID = refreshID
        let status = await center.authorizationStatus()
        guard currentID == refreshID, !Task.isCancelled else { return }
        isDenied = status == .denied
    }

    public static func live() -> NotificationAuthorizationModel {
        #if DEBUG
        // Launch-only proof override: never written to preferences or used in Release.
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-TokeiProofNotificationAuthorization"),
           arguments.indices.contains(index + 1) {
            switch arguments[index + 1] {
            case "denied": return NotificationAuthorizationModel(center: ProofAuthorization(status: .denied))
            case "allowed": return NotificationAuthorizationModel(center: ProofAuthorization(status: .authorized))
            default: break
            }
        }
        #endif
        return NotificationAuthorizationModel(center: UserNotificationCenterWrapper())
    }
}

#if DEBUG
private struct ProofAuthorization: NotificationAuthorizationReading {
    let status: UNAuthorizationStatus
    func authorizationStatus() async -> UNAuthorizationStatus { status }
}
#endif
