import AppKit
import UserNotifications

public extension RouteCopy {
    static func copyCommand(for providerID: ProviderID) -> String? {
        copyCommand(for: providerID.rawValue)
    }
}

public enum MorningCommand {
    public static let category = "morning_copy_command"
    public static let action = "copy_route_command"
    public static let commandKey = "routeCommand"

    /// Only the briefing and a last-call window own a launch-command action.
    @MainActor
    public static func response(action: String, identifier: String, command: String?,
                                pasteboard: NSPasteboard) -> NotificationRequest? {
        guard identifier.hasPrefix("morning_") || identifier.hasPrefix("burn_window|"),
              copy(action: action, command: command, pasteboard: pasteboard) else { return nil }
        return NotificationRequest(identifier: "route_command_copied", title: "Tokei", body: "Copied", sound: false)
    }

    @MainActor
    public static func copy(action: String, command: String?, pasteboard: NSPasteboard) -> Bool {
        guard action == Self.action, let command, !command.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(command, forType: .string)
    }
}
