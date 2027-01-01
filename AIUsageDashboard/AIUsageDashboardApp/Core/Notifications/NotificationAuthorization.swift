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

/// Real notification center wrapper. Marked `@unchecked Sendable` because
/// `UNUserNotificationCenter.current()` is a thread-safe singleton.
public struct UserNotificationCenterWrapper: UserNotificationCenter,
    NotificationAuthorizationReading, @unchecked Sendable {
    private let center: UNUserNotificationCenter

    public init(center: UNUserNotificationCenter = .current()) {
        self.center = center
        center.setNotificationCategories([UNNotificationCategory(
            identifier: MorningCommand.category,
            actions: [UNNotificationAction(identifier: MorningCommand.action, title: "Copy command", options: [])],
            intentIdentifiers: [], options: []
        )])
    }

    public func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        try await center.requestAuthorization(options: options)
    }

    public func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    public func add(request: NotificationRequest) async throws {
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = request.categoryIdentifier
        if let command = request.command { content.userInfo[MorningCommand.commandKey] = command }
        content.title = request.title
        content.body = request.body
        if request.sound {
            content.sound = .default
        }
        let unRequest = UNNotificationRequest(
            identifier: request.identifier,
            content: content,
            trigger: nil
        )
        try await center.add(unRequest)
    }
}

/// Injectable source of "now" so threshold logic can be tested deterministically.
public protocol Clock: Sendable {
    func now() -> Date
}

public struct SystemClock: Clock {
    public init() {}
    public func now() -> Date { Date() }
}

/// Abstracted notification center so tests never touch the real UNUserNotificationCenter.
public protocol UserNotificationCenter: Sendable {
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func add(request: NotificationRequest) async throws
}

/// Value-type description of a notification to deliver.
public struct NotificationRequest: Sendable {
    public let identifier: String
    public let title: String
    public let body: String
    public let command: String?
    public var categoryIdentifier: String { command == nil ? "" : MorningCommand.category }
    public let sound: Bool

    public init(identifier: String, title: String, body: String, sound: Bool, command: String? = nil) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.command = command
        self.sound = sound
    }
}

