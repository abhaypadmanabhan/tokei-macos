import AppKit
import UserNotifications

/// Shared launch commands for the routing row and morning notification. Never executes a command.
public enum RouteCopy {
    public static func copyCommand(for providerID: ProviderID) -> String? {
        switch providerID {
        case .codex: return "codex"
        case .claudeCode: return "claude"
        case .cursor: return "cursor-agent"
        case .gemini: return "gemini"
        case .grok: return "grok"
        case .opencode: return "opencode"
        case .copilot, .antigravity, .cline: return nil
        }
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
