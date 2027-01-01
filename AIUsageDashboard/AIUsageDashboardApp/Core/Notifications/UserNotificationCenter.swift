import Foundation
import UserNotifications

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
