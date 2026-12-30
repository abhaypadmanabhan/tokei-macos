import AppKit
import SwiftUI
import AIUsageDashboardCore

/// Start is the primary compact action. Copy and changing folders live in its menu.
struct RouteStartButton: View {
    let suggestion: RouteSuggestion
    @State private var launching = false
    @State private var failure: String?

    private var launch: RouteTerminalLaunch? {
        guard suggestion.copyCommand != nil, let provider = suggestion.target else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let inherited = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let paths = inherited.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
            + [home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let launch = RouteTerminalLaunch(provider: provider.rawValue,
            helper: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tokei"),
            searchPath: paths.joined(separator: ":"))
        return launch.isAvailable ? launch : nil
    }

    var body: some View {
        if let launch {
            HStack(spacing: 0) {
                Button("Start") { start(launch) }
                    .accessibilityLabel("Start \(suggestion.title) in Terminal")
                    .help("Start in the last project folder, or choose one on first use")
                Menu {
                    Button("Change project folder…") { _ = chooseFolder() }
                    if let command = suggestion.copyCommand {
                        Button("Copy command") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(command, forType: .string)
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .menuIndicator(.hidden)
                .accessibilityLabel("Start options")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .disabled(launching)
            .alert("Couldn't start agent", isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) {
                Button("OK") { failure = nil }
            } message: {
                Text(failure ?? "")
            }
        }
    }

    private func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose a project folder"
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = RouteTerminalLaunch.rememberedFolder(in: .standard)
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folder = panel.url,
              RouteTerminalLaunch.usableFolder(folder) else { return nil }
        UserDefaults.standard.set(folder.path, forKey: "routeProjectFolder")
        return folder
    }

    private func start(_ launch: RouteTerminalLaunch) {
        guard let folder = RouteTerminalLaunch.rememberedFolder(in: .standard) ?? chooseFolder() else { return }
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            failure = "Terminal couldn't be found."
            return
        }
        do {
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true).appendingPathComponent("Tokei/LaunchCommands", isDirectory: true)
            let file = try launch.prepare(in: directory, folder: folder)
            launching = true
            // Launch Services opens a document, with no Apple Events or Automation grant.
            NSWorkspace.shared.open([file], withApplicationAt: terminal,
                configuration: NSWorkspace.OpenConfiguration()) { _, error in
                Task { @MainActor in
                    launching = false
                    if let error {
                        try? FileManager.default.removeItem(at: file)
                        failure = error.localizedDescription
                    }
                }
            }
        } catch {
            failure = error.localizedDescription
        }
    }
}
