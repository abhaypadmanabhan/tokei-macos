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

    @MainActor
    public static func copy(action: String, command: String?, pasteboard: NSPasteboard) -> Bool {
        guard action == Self.action, let command, !command.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(command, forType: .string)
    }
}
