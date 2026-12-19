import Darwin
import Foundation

public protocol GrokLoginRefresher: Sendable {
    var isAvailable: Bool { get }
    func refresh() async -> Bool
}

public extension GrokLoginRefresher {
    var isAvailable: Bool { true }
}

/// Safe default for direct client construction, including every fixture-based test.
public struct NoopGrokLoginRefresher: GrokLoginRefresher {
    public init() {}
    public var isAvailable: Bool { false }
    public func refresh() async -> Bool { false }
}

/// Only the production provider opts in. The CLI owns all credential renewal;
/// output is discarded and no shell or inherited credential environment is used.
struct CLIGrokLoginRefresher: GrokLoginRefresher {
    private let home: URL
    private let environment: [String: String]
    private let candidates: [URL]
    var isAvailable: Bool { Self.resolveBinary(candidates: candidates) != nil }

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        candidates: [URL]? = nil
    ) {
        self.home = home
        var childEnvironment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        if let grokHome = environment["GROK_HOME"], !grokHome.isEmpty {
            childEnvironment["GROK_HOME"] = grokHome
        }
        self.environment = childEnvironment
        self.candidates = candidates ?? [
            home.appendingPathComponent(".grok/bin/grok"),
            home.appendingPathComponent(".local/bin/grok"),
            URL(fileURLWithPath: "/opt/homebrew/bin/grok"),
            URL(fileURLWithPath: "/usr/local/bin/grok")
        ]
    }

    static func resolveBinary(candidates: [URL]) -> URL? {
        let manager = FileManager.default
        return candidates.lazy.map { $0.resolvingSymlinksInPath() }.first { binary in
            guard manager.isExecutableFile(atPath: binary.path),
                  let file = try? manager.attributesOfItem(atPath: binary.path),
                  file[.type] as? FileAttributeType == .typeRegular else { return false }
            // Check the canonical parent too: a writable directory permits replacement
            // even when the executable itself is protected.
            return [binary, binary.deletingLastPathComponent()].allSatisfy { url in
                guard let attributes = try? manager.attributesOfItem(atPath: url.path),
                      let owner = attributes[.ownerAccountID] as? NSNumber,
                      let mode = attributes[.posixPermissions] as? NSNumber else { return false }
                return (owner.uint32Value == getuid() || owner.uint32Value == 0)
                    && mode.uint16Value & 0o022 == 0
            }
        }
    }

    func refresh() async -> Bool {
        guard let binary = Self.resolveBinary(candidates: candidates) else { return false }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Self.run(binary: binary, home: home, environment: environment))
            }
        }
    }

    private static func run(binary: URL, home: URL, environment: [String: String]) -> Bool {
        let child = RefreshProcess()
        let process = child.process
        process.executableURL = binary
        process.arguments = ["models"]
        process.environment = environment
        process.currentDirectoryURL = home
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let observer = NotificationCenter.default.addObserver(
            forName: Notification.Name("NSApplicationWillTerminateNotification"), object: nil, queue: nil
        ) { _ in child.stop() }
        defer { NotificationCenter.default.removeObserver(observer) }
        do { try child.start() } catch { return false }
        if child.finished.wait(timeout: .now() + 20) == .timedOut {
            child.stop()
            return false
        }
        return process.terminationReason == .exit && process.terminationStatus == 0
    }
}

/// Serialize launch and shutdown so quitting just before spawn cannot orphan a CLI.
private final class RefreshProcess: @unchecked Sendable {
    let process = Process()
    let finished = DispatchGroup()
    private let lock = NSLock()
    private var stopped = false

    func start() throws {
        try lock.withLock {
            guard !stopped else { throw CancellationError() }
            finished.enter()
            process.terminationHandler = { @Sendable [finished] _ in finished.leave() }
            do { try process.run() } catch {
                finished.leave()
                throw error
            }
        }
    }

    func stop() {
        lock.withLock {
            stopped = true
            guard process.isRunning else { return }
            process.terminate()
            if finished.wait(timeout: .now() + 5) == .timedOut, process.isRunning {
                Darwin.kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }
    }
}
