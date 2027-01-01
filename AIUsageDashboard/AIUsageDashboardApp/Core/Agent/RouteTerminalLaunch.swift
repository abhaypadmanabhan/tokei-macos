import Foundation
import Darwin

/// Only terminals with verified Launch Services support for executable .command documents.
public enum RouteTerminalChoice: String, CaseIterable, Sendable {
    case terminal = "com.apple.Terminal"
    // https://docs.warp.dev/terminal/more-features/files-and-links/ (Scripts)
    case warp = "dev.warp.Warp-Stable"

    public var name: String {
        switch self {
        case .terminal: return "Terminal"
        case .warp: return "Warp"
        }
    }

    public static func installed(isInstalled: (String) -> Bool) -> [Self] {
        allCases.filter { isInstalled($0.rawValue) }
    }

    /// Never forward unknown saved bundle IDs to Launch Services.
    public static func selected(savedBundleID: String, installed: [Self]) -> Self {
        guard let choice = Self(rawValue: savedBundleID), installed.contains(choice) else { return .terminal }
        return choice
    }
}

/// A single-use Terminal document. All variable text is a shell argument, never code.
public struct RouteTerminalLaunch {
    public let provider: String
    public let helper: URL
    public let searchPath: String

    public init(provider: String, helper: URL, searchPath: String) {
        self.provider = provider
        self.helper = helper
        self.searchPath = searchPath
    }

    /// Finder's environment often omits user-installed CLIs. Only absolute search roots are used.
    public static var defaultSearchPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let inherited = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let paths = inherited.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
            + [home.appendingPathComponent(".local/bin").path,
               "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        return paths.joined(separator: ":")
    }

    public var isAvailable: Bool {
        guard let command = RouteCopy.copyCommand(for: provider), Self.isExecutable(helper) else { return false }
        return searchPath.split(separator: ":").contains { component in
            // Never search the app's current directory for an agent.
            guard component.hasPrefix("/") else { return false }
            return Self.isExecutable(URL(fileURLWithPath: String(component)).appendingPathComponent(command))
        }
    }

    public static func usableFolder(_ folder: URL) -> Bool {
        guard folder.isFileURL, !folder.path.utf8.contains(0) else { return false }
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.path, isDirectory: &directory)
            && directory.boolValue && access(folder.path, R_OK | X_OK) == 0
    }

    /// Missing/unreadable remembered folders behave like first use.
    public static func rememberedFolder(in defaults: UserDefaults) -> URL? {
        guard let path = defaults.string(forKey: "routeProjectFolder") else { return nil }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        return usableFolder(folder) ? folder : nil
    }

    public func prepare(in directory: URL, folder: URL, snapshot: URL? = nil) throws -> URL {
        guard isAvailable else { throw LaunchError.unavailable }
        guard Self.usableFolder(folder) else { throw LaunchError.folderUnavailable }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let attributes = try manager.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
            throw LaunchError.unsafeDirectory
        }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let file = directory.appendingPathComponent(UUID().uuidString + ".command")
        // O_EXCL + O_NOFOLLOW and mode at creation leave no public or symlink window.
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o700))
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            let snapshotEnvironment = snapshot.map { "export TOKEI_SNAPSHOT_PATH=\(Self.quote($0.path))\n" } ?? ""
            let script = """
            #!/bin/sh
            /bin/rm -- \(Self.quote(file.path)) || exit 1
            cd -- \(Self.quote(folder.path)) || exit 1
            export PATH=\(Self.quote(searchPath))
            \(snapshotEnvironment)exec \(Self.quote(helper.path)) start --for \(Self.quote(provider))

            """
            try handle.write(contentsOf: Data(script.utf8))
            try handle.close()
            return file
        } catch {
            try? handle.close()
            try? manager.removeItem(at: file)
            throw error
        }
    }

    private static func isExecutable(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory)
            && !directory.boolValue && FileManager.default.isExecutableFile(atPath: url.path)
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    public enum LaunchError: LocalizedError {
        case unavailable, folderUnavailable, unsafeDirectory

        public var errorDescription: String? {
            switch self {
            case .unavailable: return "The recommended agent or bundled helper is no longer installed."
            case .folderUnavailable: return "Choose a project folder that you can open."
            case .unsafeDirectory: return "Tokei couldn't create a private launch folder."
            }
        }
    }
}
