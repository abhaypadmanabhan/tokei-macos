import AppKit
import SwiftUI
import AIUsageDashboardCore

struct AccountSetupSection: View {
    @EnvironmentObject private var viewModel: DashboardViewModel
    @State private var provider = ProviderID.claudeCode
    @State private var name = "work"
    @State private var message: String?
    @State private var registered = UserDefaults.standard.stringArray(forKey: CodexProvider.localProfilesKey) ?? []

    @State private var folders = UserDefaults.standard.stringArray(
        forKey: AntigravityConversationParser.historyFoldersKey
    ) ?? []

    private var isClaude: Bool { provider == .claudeCode }
    private var folder: String { (isClaude ? ".claude-" : ".codex-") + name }
    private var command: String {
        isClaude ? "CLAUDE_CONFIG_DIR=~/\(folder) claude" : "mkdir -p ~/\(folder) && CODEX_HOME=~/\(folder) codex"
    }

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: PadzySpace.m) {
                Picker("Provider", selection: $provider) {
                    Text("Claude Code").tag(ProviderID.claudeCode)
                    Text("Codex").tag(ProviderID.codex)
                    Text("Antigravity").tag(ProviderID.antigravity)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if provider == .antigravity {
                    historySetup
                } else {
                    profileSetup
                }
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            .font(.sans(size: 13))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, PadzySpace.s)
        } label: {
            Label("Add account", systemImage: "person.badge.plus")
                .font(.sans(size: 14, weight: .semibold))
        }
        .onChange(of: provider) { message = nil }
        .onChange(of: name) { message = nil }
    }

    @ViewBuilder private var historySetup: some View {
        Text("Select an Antigravity conversations folder. Only local usage is combined.")
        Button("Choose conversations folder…") {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.showsHiddenFiles = true
            guard panel.runModal() == .OK, let path = panel.url?.path else { return }
            guard let url = AntigravityConversationParser.historyFolder(path) else {
                message = "Choose a conversations folder inside an antigravity or antigravity-cli directory."
                return
            }
            if !folders.contains(url.path) {
                folders.append(url.path)
                saveFolders()
            }
        }
        ForEach(folders, id: \.self) { path in
            HStack {
                Text((path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(2).truncationMode(.middle).help(path)
                Spacer()
                Button("Remove") {
                    folders.removeAll { $0 == path }
                    saveFolders()
                }
            }
        }
    }

    private func saveFolders() {
        UserDefaults.standard.set(folders, forKey: AntigravityConversationParser.historyFoldersKey)
        message = nil
        Task { await viewModel.refresh(afterSettingsChange: true) }
    }

    @ViewBuilder private var profileSetup: some View {
        TextField("Profile name", text: $name)
        if CodexProvider.isValidProfileName(name) {
            setup
        } else {
            Text("Use 1–48 letters A–Z, numbers, hyphens or underscores.")
        }
        if !isClaude {
            ForEach(registered, id: \.self) { profile in
                HStack {
                    Text("~/.codex-\(profile)")
                    Spacer()
                    Button("Stop tracking") {
                        registered.removeAll { $0 == profile }
                        saveProfiles()
                        message = "Removed from this list. Local files are unchanged."
                        Task { await viewModel.refresh(afterSettingsChange: true) }
                    }
                    .accessibilityLabel("Stop tracking \(profile)")
                }
            }
        }
    }

    @ViewBuilder private var setup: some View {
        Text("Already use ~/\(folder)? Rescan below. Otherwise run this in Terminal, "
             + "sign in and start a session. Use this command each time you work in this profile.")
        Text(command)
            .font(.system(size: 12, design: .monospaced))
            .textSelection(.enabled)
        HStack {
            Button("Copy command") {
                NSPasteboard.general.clearContents()
                message = NSPasteboard.general.setString(command, forType: .string)
                    ? "Command copied." : "Select the command above to copy it."
            }
            Button(viewModel.isLoading ? "Scanning…" : "Add and rescan", action: add)
                .disabled(viewModel.isLoading)
        }
        Text(isClaude
             ? "Claude profiles with project logs appear automatically. Profiles with the same sign-in count once."
             : "Extra Codex profiles use local session logs, including any recorded plan limits.")
            .foregroundStyle(.secondary)
    }

    private func add() {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(folder)
        let logs = root.appendingPathComponent(isClaude ? "projects" : "sessions")
        guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              (try? logs.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              (try? logs.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            message = "No local folder at ~/\(folder)/\(logs.lastPathComponent). Start a session there, then rescan."
            return
        }
        if !isClaude && !registered.contains(name) {
            registered.append(name)
            saveProfiles()
        }
        AddAgentModel.add(provider)
        message = "Scanning ~/\(folder)…"
        let selected = provider
        let profile = name
        Task {
            await viewModel.refresh(afterSettingsChange: true)
            guard provider == selected, name == profile else { return }
            let title = isClaude ? "Claude Code" : "Codex"
            message = viewModel.errorMessage ?? "Check \(title) for usage. Profiles sharing a sign-in appear together."
        }
    }

    private func saveProfiles() {
        UserDefaults.standard.set(registered, forKey: CodexProvider.localProfilesKey)
    }
}
