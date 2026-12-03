import Darwin
import Foundation

/// A stdio JSON-RPC connection to `codex app-server`, shared by the rate-limit probe and
/// Tokei's own Codex sign-in. Authentication stays inside the CLI: Tokei sends requests and
/// reads results, and never opens a file in the CODEX_HOME it points the server at.
enum CodexAppServer {
    typealias Failure = CodexRateLimitClient.ProbeError

    /// Spawns the server with `CODEX_HOME=root`, runs `body`, then kills the process group.
    /// `timeout` covers the whole session unless `body` moves the deadline.
    static func withSession<T>(
        binary: URL,
        root: URL,
        timeout: TimeInterval,
        isCancelled: @escaping () -> Bool = { false },
        _ body: (inout Session) throws -> T
    ) throws -> T {
        let input = Pipe()
        let output = Pipe()
        defer {
            try? input.fileHandleForReading.close()
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            try? output.fileHandleForWriting.close()
        }
        // A dead CLI must produce a write error, never a process-wide SIGPIPE.
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let deadline = ProcessInfo.processInfo.systemUptime + max(0, timeout)
        let pid = try spawn(binary: binary, root: root, input: input, output: output)
        defer {
            // Kill even if the wrapper already exited: its descendants still own this group.
            Darwin.kill(-pid, SIGKILL)
            // And the child itself, in case it left the group (setsid): waitpid would block.
            Darwin.kill(pid, SIGKILL)
            while waitpid(pid, nil, 0) == -1 && errno == EINTR {}
        }
        try input.fileHandleForReading.close()
        try output.fileHandleForWriting.close()
        var session = Session(
            input: input.fileHandleForWriting,
            reader: Reader(
                descriptor: output.fileHandleForReading.fileDescriptor,
                deadline: deadline,
                isCancelled: isCancelled
            )
        )
        return try body(&session)
    }

    struct Session {
        let input: FileHandle
        var reader: Reader
        private var nextID = 1

        init(input: FileHandle, reader: Reader) {
            self.input = input
            self.reader = reader
        }

        /// Restarts the clock for the reads that follow, e.g. while a person enters a code.
        mutating func setTimeout(_ seconds: TimeInterval) {
            reader.deadline = ProcessInfo.processInfo.systemUptime + max(0, seconds)
        }

        mutating func handshake() throws {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.9.0"
            _ = try request("initialize", params: [
                "clientInfo": ["name": "tokei", "title": "Tokei", "version": version]
            ])
            try notify("initialized")
        }

        mutating func request(_ method: String, params: Any = NSNull()) throws -> [String: Any] {
            let id = nextID
            nextID += 1
            try send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
            return try reader.response(id: id)
        }

        func notify(_ method: String, params: Any? = nil) throws {
            var message: [String: Any] = ["jsonrpc": "2.0", "method": method]
            if let params { message["params"] = params }
            try send(message)
        }

        /// The params of the next server notification named `method`; other traffic is skipped.
        mutating func notification(_ method: String) throws -> [String: Any] {
            while true {
                let message = try reader.message()
                guard message["id"] == nil, message["method"] as? String == method else { continue }
                return message["params"] as? [String: Any] ?? [:]
            }
        }

        private func send(_ message: [String: Any]) throws {
            var data = try JSONSerialization.data(withJSONObject: message)
            data.append(0x0A)
            try input.write(contentsOf: data)
        }
    }

    /// POSIX poll/read, like MCPFrameReader: never block on a partial newline or let a noisy
    /// child grow the buffer without a bound. Polls in 100 ms steps so cancellation is prompt.
    struct Reader {
        let descriptor: Int32
        var deadline: TimeInterval
        let isCancelled: () -> Bool
        private var buffer = Data()
        private var totalBytes = 0

        init(descriptor: Int32, deadline: TimeInterval, isCancelled: @escaping () -> Bool) {
            self.descriptor = descriptor
            self.deadline = deadline
            self.isCancelled = isCancelled
        }

        mutating func response(id: Int) throws -> [String: Any] {
            while true {
                let message = try message()
                guard message["id"] as? Int == id else { continue }
                guard let result = message["result"] as? [String: Any] else { throw Failure.invalidResponse }
                return result
            }
        }

        /// The next line that parses as a JSON object.
        mutating func message() throws -> [String: Any] {
            while true {
                guard !isCancelled() else { throw Failure.cancelled }
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.timeout }
                guard let newline = buffer.firstIndex(of: 0x0A) else {
                    try readChunk()
                    continue
                }
                let line = Data(buffer[..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                if let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                    return message
                }
            }
        }

        private mutating func readChunk() throws {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw Failure.timeout }
            var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pollDescriptor, 1, Int32(min(100, ceil(remaining * 1000))))
            if ready < 0 {
                if errno == EINTR { return }
                throw Failure.processExited
            }
            guard ready > 0 else { return }
            var bytes = [UInt8](repeating: 0, count: 16 * 1024)
            let count = Darwin.read(descriptor, &bytes, bytes.count)
            if count < 0, errno == EINTR { return }
            guard count > 0 else { throw Failure.processExited }
            totalBytes += count
            guard totalBytes <= CodexRateLimitClient.maximumOutputBytes else { throw Failure.oversizedOutput }
            buffer.append(contentsOf: bytes.prefix(count))
        }
    }

    /// Set the group atomically at spawn; setpgid after Process.run races exec.
    private static func spawn(binary: URL, root: URL, input: Pipe, output: Pipe) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_adddup2(&actions, input.fileHandleForReading.fileDescriptor, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, output.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)
        var environment = ProcessInfo.processInfo.environment
        environment["CODEX_HOME"] = root.path
        // Node-backed installations need their sibling node when launched from Finder.
        environment["PATH"] = binary.deletingLastPathComponent().path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        let arguments = [binary.path, "app-server"].map { strdup($0) } + [nil]
        let variables = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            arguments.forEach { free($0) }
            variables.forEach { free($0) }
        }
        var pid: pid_t = 0
        let result = arguments.withUnsafeBufferPointer { argv in
            variables.withUnsafeBufferPointer { env in
                guard let argvBase = argv.baseAddress, let envBase = env.baseAddress else { return EINVAL }
                return posix_spawn(&pid, binary.path, &actions, &attributes, argvBase, envBase)
            }
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
        return pid
    }
}
