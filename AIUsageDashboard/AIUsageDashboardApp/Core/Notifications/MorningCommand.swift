import AppKit
import CoreFoundation
import UserNotifications

public extension RouteCopy {
    static func copyCommand(for providerID: ProviderID) -> String? {
        copyCommand(for: providerID.rawValue)
    }

    /// UI/notification command. The standalone start command keeps the bare mapping above.
    static func copyCommand(for providerID: ProviderID, snapshots: [ProviderSnapshot], now: Date,
                            accountID: String? = nil,
                            helperIsCurrent: Bool = installedHelperIsCurrent()) -> String? {
        let bare = copyCommand(for: providerID)
        guard helperIsCurrent, let bare,
              let provider = snapshots.first(where: { $0.providerID == providerID }),
              let accounts = provider.accounts, accounts.count > 1 else { return bare }
        let plan = RoutePlan.make(snapshots: [provider], now: now)
        // Match start's first ready row with an executable selector, using the source
        // ordinal rather than the label (labels need not be unique).
        let selected = plan.rows.first { row in
            guard row.disposition == .ready,
                  let ordinal = Int(row.id.split(separator: ":").last ?? ""),
                  accounts.indices.contains(ordinal - 1) else { return false }
            return accounts[ordinal - 1].selector?.executable(forProvider: providerID.rawValue) != nil
        }
        guard let selected, let ordinal = Int(selected.id.split(separator: ":").last ?? "") else { return bare }
        if accountID == nil && selected.id != plan.recommendation?.id { return bare }
        let account = accounts[ordinal - 1]
        if let accountID, account.accountID != accountID && account.id != accountID { return bare }
        return "tokei start --for \(providerID.rawValue)"
    }

    /// Read the installed executable's embedded version without launching a process.
    /// Finder-launched apps often lack ~/.local/bin in PATH; that is our install location.
    static func installedHelperIsCurrent(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        path: String = ProcessInfo.processInfo.environment["PATH"] ?? "",
        appVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    ) -> Bool {
        let candidates = path.split(separator: ":").map {
            URL(fileURLWithPath: String($0)).appendingPathComponent("tokei")
        }
            + [home.appendingPathComponent(".local/bin/tokei")]
        guard let helper = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }),
              let info = CFBundleCopyInfoDictionaryForURL(helper.resolvingSymlinksInPath() as CFURL) as? [String: Any],
              let version = info["CFBundleShortVersionString"] as? String else { return false }
        return helperVersionIsCurrent(version, appVersion: appVersion)
    }

    static func helperVersionIsCurrent(_ helper: String?, appVersion: String?) -> Bool {
        func valid(_ version: String) -> Bool {
            !version.isEmpty && version.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber }
            }
        }
        guard let helper, let appVersion, valid(helper), valid(appVersion) else { return false }
        return helper.compare(appVersion, options: .numeric) != .orderedAscending
    }
}

public enum MorningCommand {
    public static let category = "morning_copy_command"
    public static let action = "copy_route_command"
    public static let commandKey = "routeCommand"

    /// Only briefings, last-call windows and quota route warnings own this action.
    @MainActor
    public static func response(action: String, identifier: String, command: String?,
                                pasteboard: NSPasteboard) -> NotificationRequest? {
        guard identifier.hasPrefix("morning_") || identifier.hasPrefix("burn_window|")
                || identifier.hasPrefix("quota_limit|") || identifier.hasPrefix("quota_prediction|"),
              copy(action: action, command: command, pasteboard: pasteboard) else { return nil }
        return NotificationRequest(identifier: "route_command_copied", title: "Tokei", body: "Copied", sound: false)
    }

    @MainActor
    public static func copy(action: String, command: String?, pasteboard: NSPasteboard) -> Bool {
        let allowed: Set<String> = ["codex", "claude", "cursor-agent", "gemini", "grok", "opencode",
                                    "tokei start --for codex", "tokei start --for claude_code"]
        guard action == Self.action, let command, allowed.contains(command) else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(command, forType: .string)
    }
}
