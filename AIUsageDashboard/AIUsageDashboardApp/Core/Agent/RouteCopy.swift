/// Shared launch commands for the UI, notifications and standalone CLI.
/// Foundation-only: this file is also compiled directly into the CLI target.
public enum RouteCopy {
    public static func copyCommand(for providerID: String) -> String? {
        switch providerID {
        case "codex": return "codex"
        case "claude_code": return "claude"
        case "cursor": return "cursor-agent"
        case "gemini": return "gemini"
        case "grok": return "grok"
        case "opencode": return "opencode"
        default: return nil
        }
    }
}
