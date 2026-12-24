import Foundation
import Darwin

public enum AgentClient: String, CaseIterable, Sendable, Identifiable {
    case claude, codex, cursor
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .cursor: return "Grok Build"
        }
    }
}

public struct AgentConnectionState: Sendable {
    public let client: AgentClient
    public let detected: Bool
    public let connected: Bool
    public let message: String?
}

public enum AgentConnectionError: LocalizedError {
    case failed(String)
    public var errorDescription: String? {
        switch self { case .failed(let message): return message }
    }
}

/// The app and standalone helper compile this exact file. Commands use literal argv,
/// never a shell. Only Cursor's MCP file is edited directly; CLI clients own their formats.
public struct AgentConnection: Sendable {
    public let home: URL
    public let environment: [String: String]
    public let helper: URL
    private let applicationsDirectory: URL
    private let fallbackDirectories: [String]

    public init(helper: URL, environment: [String: String] = ProcessInfo.processInfo.environment,
                fallbackDirectories: [String] = ["/opt/homebrew/bin", "/usr/local/bin"],
                applicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true)) {
        self.helper = helper.standardizedFileURL.resolvingSymlinksInPath()
        self.home = URL(fileURLWithPath: environment["HOME"] ?? NSHomeDirectory(), isDirectory: true)
        self.environment = environment
        self.fallbackDirectories = fallbackDirectories
        self.applicationsDirectory = applicationsDirectory
    }

    public static var runningHelper: URL {
        if let executable = Bundle.main.executableURL { return executable.resolvingSymlinksInPath() }
        return URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    }

    public func binary(for client: AgentClient) -> URL? {
        guard client != .cursor else { return nil }
        let directories = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + [home.appendingPathComponent(".local/bin").path] + fallbackDirectories
        return directories.lazy.filter { $0.hasPrefix("/") }.map {
            URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(client.rawValue)
        }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Shared by Settings and the CLI; detection never reads client configuration.
    public func stateDetectedWithoutReadingConfig(_ client: AgentClient) -> Bool {
        if client == .cursor {
            return FileManager.default.fileExists(atPath: home.appendingPathComponent(".cursor").path)
                || ["Cursor.app", "Grok Build.app"].contains {
                    FileManager.default.fileExists(atPath: applicationsDirectory.appendingPathComponent($0).path)
                }
        }
        return binary(for: client) != nil
    }

    public func state(for client: AgentClient) -> AgentConnectionState {
        do {
            if client == .cursor {
                let config = try cursorConfig(at: cursorURL).values
                let servers = config["mcpServers"] as? [String: Any] ?? [:]
                let detected = stateDetectedWithoutReadingConfig(client)
                return AgentConnectionState(client: client, detected: detected,
                                            connected: servers["tokei"] != nil, message: nil)
            }
            guard let binary = binary(for: client) else {
                return AgentConnectionState(client: client, detected: false, connected: false, message: nil)
            }
            let result = try run(binary, arguments: getArguments(client))
            let scopeFix = client == .claude && result.status == 0 ? claudeScopeFix(result.output) : nil
            return AgentConnectionState(client: client, detected: true, connected: result.status == 0 && scopeFix == nil,
                message: scopeFix ?? (result.status != 0 && !isMissing(result.output)
                    ? "Could not read the connection. Open \(client.name) once, then reopen Settings." : nil))
        } catch {
            return AgentConnectionState(client: client, detected: true, connected: false,
                                        message: error.localizedDescription)
        }
    }

    /// Dry runs never execute a client or inspect a config file.
    public func change(_ client: AgentClient, install: Bool, dryRun: Bool = false) throws -> String {
        do { return try performChange(client, install: install, dryRun: dryRun) }
        catch let error as AgentConnectionError { throw error }
        catch {
            throw AgentConnectionError.failed("\(client.name) could not save its tokei connection. Check that its configuration folder is writable, then retry.")
        }
    }

    private func performChange(_ client: AgentClient, install: Bool, dryRun: Bool) throws -> String {
        if install { try requireInstalledLocation() }
        if client == .cursor {
            if dryRun {
                return "Would \(install ? "register" : "remove") tokei in \(cursorURL.path)\(install ? ": \(quoted(helper.path)) mcp" : "")."
            }
            return try changeCursor(install: install)
        }
        guard let binary = binary(for: client) else {
            throw AgentConnectionError.failed("\(client.name) command was not found. Install \(client.name), then try again.")
        }
        let arguments = install
            ? ["mcp", "add"] + (client == .claude ? ["--scope", "user"] : []) + ["tokei", "--", helper.path, "mcp"]
            : ["mcp", "remove"] + (client == .claude ? ["--scope", "user"] : []) + ["tokei"]
        if dryRun { return "Would run: " + ([binary.path] + arguments).map(quoted).joined(separator: " ") }
        let existing = try run(binary, arguments: getArguments(client))
        if !install, client == .claude, existing.status == 0, let fix = claudeScopeFix(existing.output) {
            throw AgentConnectionError.failed(fix)
        }
        if install, existing.status == 0 {
            if matches(existing.output, client: client) { return "\(client.name): tokei is already connected; no change." }
            throw AgentConnectionError.failed("\(client.name) already has a different tokei connection. Disconnect it first, then connect again.")
        }
        if !install, existing.status != 0, isMissing(existing.output) {
            return "\(client.name): tokei is already disconnected; no change."
        }
        if existing.status != 0, !isMissing(existing.output) {
            throw AgentConnectionError.failed("\(client.name) could not read its tokei connection. Run \(client.rawValue) mcp get tokei to check it, then retry.")
        }
        let result = try run(binary, arguments: arguments)
        guard result.status == 0 else {
            throw AgentConnectionError.failed("\(client.name) did not \(install ? "connect" : "disconnect") tokei. Run \(client.rawValue) mcp --help to check your client, then retry.")
        }
        let after = try run(binary, arguments: getArguments(client))
        guard install ? (after.status == 0 && matches(after.output, client: client))
                      : (after.status != 0 && isMissing(after.output)) else {
            throw AgentConnectionError.failed("\(client.name) did not confirm the change. Check \(client.rawValue) mcp get tokei before retrying.")
        }
        return "\(client.name): \(install ? "connected" : "disconnected") tokei\(install ? " (\(helper.path) mcp)" : "")."
    }

    public func installCommand(force: Bool = false, includePATHHint: Bool = true) throws -> String {
        do { return try performInstallCommand(force: force, includePATHHint: includePATHHint) }
        catch let error as AgentConnectionError { throw error }
        catch {
            throw AgentConnectionError.failed("The tokei command could not be installed. Check that ~/.local/bin is writable, then retry.")
        }
    }

    private func performInstallCommand(force: Bool, includePATHHint: Bool) throws -> String {
        try requireInstalledLocation()
        let directory = home.appendingPathComponent(".local/bin", isDirectory: true)
        let link = directory.appendingPathComponent("tokei")
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: helper.path) else {
            throw AgentConnectionError.failed("The bundled tokei command is missing. Reinstall Tokei, then try again.")
        }
        let attributes = try? fm.attributesOfItem(atPath: link.path)
        if attributes != nil {
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) == helper.path {
                return "tokei command is already installed; no change." + (includePATHHint ? pathHint(directory) : "")
            }
            guard force, attributes?[.type] as? FileAttributeType != .typeDirectory else {
                throw AgentConnectionError.failed("\(link.path) already points elsewhere. Run tokei install --force to replace the file or link.")
            }
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        // Rename a sibling symlink over the old entry: no interval with a missing command.
        let pending = directory.appendingPathComponent(".tokei-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: pending) }
        try fm.createSymbolicLink(atPath: pending.path, withDestinationPath: helper.path)
        guard Darwin.rename(pending.path, link.path) == 0 else {
            throw AgentConnectionError.failed("The tokei command could not be installed. Check that you can write to \(directory.path), then retry.")
        }
        return "Installed \(link.path) → \(helper.path)." + (includePATHHint ? pathHint(directory) : "")
    }

    private func pathHint(_ directory: URL) -> String {
        let paths = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return paths.contains(directory.path) ? "" : "\nAdd ~/.local/bin to PATH in your shell settings: export PATH=\"$HOME/.local/bin:$PATH\""
    }

    private func requireInstalledLocation() throws {
        guard !helper.path.hasPrefix("/Volumes/"), !helper.path.contains("/AppTranslocation/") else {
            throw AgentConnectionError.failed("Move Tokei to Applications, then retry.")
        }
    }

    private var cursorURL: URL { home.appendingPathComponent(".cursor/mcp.json") }

    /// Create with owner-only permissions, refusing any existing file or link. No chmod
    /// follows either the configuration link or a pre-existing backup link.
    private func writeNewFile(_ data: Data, to url: URL) throws {
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private func getArguments(_ client: AgentClient) -> [String] {
        ["mcp", "get", "tokei"] + (client == .codex ? ["--json"] : [])
    }

    private func matches(_ output: String, client: AgentClient) -> Bool {
        if client == .codex,
           let object = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
           let transport = object["transport"] as? [String: Any] {
            return transport["command"] as? String == helper.path && transport["args"] as? [String] == ["mcp"]
        }
        let lines = output.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        return claudeScopeFix(output) == nil
            && lines.contains("Command: \(helper.path)") && lines.contains("Args: mcp")
    }

    private func claudeScopeFix(_ output: String) -> String? {
        let lines = output.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.contains(where: { $0.hasPrefix("Scope: User config") }) { return nil }
        for scope in ["local", "project"] where lines.contains(where: {
            $0.hasPrefix("Scope: \(scope.capitalized) config")
        }) {
            return "tokei is registered in Claude's \(scope) config. Run claude mcp remove tokei -s \(scope), then retry."
        }
        return "Claude Code did not identify the connection's scope. Run claude mcp get tokei to check it, then retry."
    }

    private func isMissing(_ output: String) -> Bool {
        let lower = output.lowercased()
        return lower.contains("no mcp server found") || lower.contains("no mcp server named")
    }

    private func quoted(_ value: String) -> String {
        if value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-").contains($0) }) {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private struct CommandResult { let status: Int32; let output: String }

    private func run(_ binary: URL, arguments: [String]) throws -> CommandResult {
        // A private capture file avoids pipe backpressure. Child output is only parsed,
        // never surfaced to users (client diagnostics can include sensitive config).
        let capture = FileManager.default.temporaryDirectory.appendingPathComponent("tokei-connect-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: capture.path, contents: nil, attributes: [.posixPermissions: 0o600])
        defer { try? FileManager.default.removeItem(at: capture) }
        let handle = try FileHandle(forWritingTo: capture)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        var env = environment
        // Profile variables must stay exactly as the user supplied them: inserting one
        // changes the client's configuration location. Only enrich PATH for GUI launches.
        env["PATH"] = ([binary.deletingLastPathComponent().path] + fallbackDirectories
            + [environment["PATH"] ?? ""]).filter { !$0.isEmpty }.joined(separator: ":")
        process.environment = env
        process.currentDirectoryURL = home
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = handle
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { @Sendable _ in finished.signal() }
        try process.run()
        if finished.wait(timeout: .now() + 12) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 1) == .timedOut { Darwin.kill(process.processIdentifier, SIGKILL) }
            throw AgentConnectionError.failed("\(binary.lastPathComponent) took too long to respond. Open the client once, then retry.")
        }
        let readHandle = try FileHandle(forReadingFrom: capture)
        defer { try? readHandle.close() }
        let data = try readHandle.read(upToCount: 131_072) ?? Data()
        return CommandResult(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }
}

extension AgentConnection {
    private func cursorConfig(at url: URL) throws -> (values: [String: Any], data: Data?) {
        guard FileManager.default.fileExists(atPath: url.path) else { return ([:], nil) }
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["mcpServers"] == nil || object["mcpServers"] is [String: Any] else {
            throw AgentConnectionError.failed(
                "Grok Build's mcp.json is not a valid MCP object. Fix its JSON, then retry; Tokei kept the file."
            )
        }
        return (object, data)
    }

    private func changeCursor(install: Bool) throws -> String {
        // Keep a dotfiles-manager symlink in place. Stage and rename beside its target.
        let target = cursorURL.resolvingSymlinksInPath()
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: cursorURL.path)) != nil,
           !FileManager.default.fileExists(atPath: target.path) {
            throw AgentConnectionError.failed(
                "Grok Build's mcp.json points to a missing file. Restore it, then retry; Tokei changed nothing."
            )
        }
        let document = try cursorConfig(at: target)
        var config = document.values
        var servers = config["mcpServers"] as? [String: Any] ?? [:]
        let wanted: [String: Any] = ["command": helper.path, "args": ["mcp"]]
        if install, let current = servers["tokei"] {
            if let current = current as? [String: Any], NSDictionary(dictionary: current).isEqual(to: wanted) {
                return "Grok Build: tokei is already connected; no change."
            }
            throw AgentConnectionError.failed(
                "Grok Build already has a different tokei connection. Disconnect it first, then connect again."
            )
        }
        if !install, servers["tokei"] == nil { return "Grok Build: tokei is already disconnected; no change." }
        if install { servers["tokei"] = wanted } else { servers.removeValue(forKey: "tokei") }
        config["mcpServers"] = servers
        let fm = FileManager.default
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let backup = URL(fileURLWithPath: cursorURL.path + ".bak")
        if let original = document.data, (try? fm.attributesOfItem(atPath: backup.path)) == nil {
            try writeNewFile(original, to: backup)
        }
        let data = try JSONSerialization.data(withJSONObject: config,
                                               options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let pending = target.deletingLastPathComponent().appendingPathComponent(".tokei-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: pending) }
        try writeNewFile(data, to: pending)
        guard Darwin.rename(pending.path, target.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return "Grok Build: \(install ? "connected" : "disconnected") tokei in \(cursorURL.path)."
    }
}
