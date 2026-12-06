import Foundation

/// Tokei's own Codex login ("Sign in with ChatGPT"). It runs `codex app-server` with
/// `CODEX_HOME` set to a Tokei-owned folder (mode 0700) and drives the device-code login over
/// JSON-RPC. The CLI writes and refreshes its own credentials there; Tokei never opens,
/// copies or logs a file in that folder, and only keeps the plan name it is told.
/// A login runs in its own staging folder and replaces `home` only once it succeeds, so a
/// failed or cancelled attempt never touches a login that already works.
public struct CodexSignIn: Sendable {
    public struct DeviceCode: Sendable, Equatable {
        public let verificationURL: URL
        public let userCode: String
        /// When Tokei stops waiting for this code.
        public let expiresAt: Date

        /// ChatGPT's device page. Tokei opens this fixed address, never a link Codex prints.
        public static let devicePage = URL(string: "https://auth.openai.com/codex/device")!

        /// Codex must name exactly the device page; any other link fails the sign-in.
        static func isTrusted(_ url: URL) -> Bool {
            url.absoluteString == devicePage.absoluteString
        }
    }

    public struct Account: Sendable, Equatable {
        /// The ChatGPT plan, e.g. "Pro"; nil when Codex does not know it.
        public let plan: String?

        public var label: String {
            plan.map { "Signed in with ChatGPT (\($0))" } ?? "Signed in with ChatGPT"
        }
    }

    public enum State: Sendable, Equatable {
        case signedOut
        /// Tokei's folder exists but Codex no longer reports a ChatGPT account.
        case expired
        case signedIn(Account)
    }

    public enum Failure: Error, Equatable {
        case missingCLI, cancelled, timedOut, rejected, serverBroken, untrustedLink, removeFailed, storageFailed

        /// Plain words for the Settings row; nil when nothing needs saying.
        public var message: String? {
            switch self {
            case .missingCLI: return "Install the Codex CLI first: npm install -g @openai/codex"
            case .cancelled: return nil
            case .timedOut: return "The sign-in timed out. Try again."
            case .rejected: return "ChatGPT did not accept the sign-in. Try again."
            case .serverBroken: return "Codex did not respond. Update the Codex CLI and try again."
            case .untrustedLink: return "Codex sent a sign-in link that is not ChatGPT's. Tokei did not open it."
            case .removeFailed: return "Couldn't remove Tokei's ChatGPT sign-in. Try again."
            case .storageFailed: return "Tokei couldn't save the sign-in on this Mac. Check disk space and try again."
            }
        }
    }

    public static var defaultHome: URL {
        BearerUsageTransport.defaultStorageDirectory().appendingPathComponent("codex-home", isDirectory: true)
    }

    public let home: URL
    private let resolve: @Sendable () -> URL?
    private let loginTimeout: TimeInterval
    private let requestTimeout: TimeInterval = 10
    /// Runs once Codex has reported success, just before the login is installed.
    private let beforeInstall: @Sendable () -> Void

    /// Every change to a sign-in folder (install, delete) takes this lock, so a sign-in and a
    /// sign-out in this process never interleave their file moves.
    private static let credentialLock = NSLock()

    public init(
        home: URL = CodexSignIn.defaultHome,
        resolveBinary: (@Sendable () -> URL?)? = nil,
        loginTimeout: TimeInterval = 15 * 60
    ) {
        self.init(home: home, resolveBinary: resolveBinary, loginTimeout: loginTimeout, beforeInstall: {})
    }

    init(
        home: URL,
        resolveBinary: (@Sendable () -> URL?)?,
        loginTimeout: TimeInterval,
        beforeInstall: @escaping @Sendable () -> Void
    ) {
        self.home = home
        self.resolve = resolveBinary ?? { CodexRateLimitClient.resolveBinary() }
        self.loginTimeout = loginTimeout
        self.beforeInstall = beforeInstall
    }

    public var isCLIInstalled: Bool { resolve() != nil }

    /// Whether Tokei's folder exists, so there is something to remove even without the CLI.
    public var hasStoredLogin: Bool { FileManager.default.fileExists(atPath: home.path) }

    /// Whether Tokei's own folder holds a login. Never starts Codex when the folder is absent.
    public func state() async throws -> State {
        guard FileManager.default.fileExists(atPath: home.path) else { return .signedOut }
        let binary = try binaryOrThrow()
        let account = try await Self.background { [home, requestTimeout] _ in
            try CodexAppServer.withSession(binary: binary, root: home, timeout: requestTimeout) { session in
                try session.handshake()
                return Self.account(from: try session.request("account/read", params: [:]))
            }
        }
        return account.map(State.signedIn) ?? .expired
    }

    /// Starts a device-code login, hands the link and code to `onCode`, and waits for Codex
    /// to report the result. Task cancellation cancels the login, up to the moment it is
    /// installed. The login is written to a fresh staging folder that replaces `home` only on
    /// success; a failure or cancellation deletes only the staging folder.
    public func signIn(onCode: @escaping @Sendable (DeviceCode) -> Void) async throws -> Account {
        let binary = try binaryOrThrow()
        let staging = try prepareStaging()
        defer { try? FileManager.default.removeItem(at: staging) }
        let account = try await Self.background { [requestTimeout, loginTimeout] isCancelled in
            try CodexAppServer.withSession(
                binary: binary, root: staging, timeout: requestTimeout, isCancelled: isCancelled
            ) { session in
                try Self.login(&session, loginTimeout: loginTimeout, requestTimeout: requestTimeout, onCode: onCode)
            }
        }
        beforeInstall()
        try Self.credentialLock.withLock {
            // Checked under the lock: a Cancel that lands after Codex's last reply still wins.
            guard !Task.isCancelled else { throw Failure.cancelled }
            try install(staging)
        }
        return account
    }

    /// Ends Tokei's login. With `revoke`, Codex logs out first (a network call, so the row
    /// skips it when live quota is off or the CLI is gone). The folder and any leftover
    /// staging folders are then deleted whatever Codex said; a failed delete throws.
    public func signOut(revoke: Bool = true) async throws {
        let signedOutLogin = fileNumber(home)
        if revoke, hasStoredLogin, let binary = resolve() {
            _ = try? await Self.background { [home, requestTimeout] _ in
                try CodexAppServer.withSession(binary: binary, root: home, timeout: requestTimeout) { session in
                    try session.handshake()
                    _ = try session.request("account/logout")
                }
            }
        }
        let manager = FileManager.default
        let parent = home.deletingLastPathComponent()
        let leftovers = ((try? manager.contentsOfDirectory(atPath: parent.path)) ?? [])
            .filter { $0.hasPrefix(stagingPrefix) }
            .map { parent.appendingPathComponent($0, isDirectory: true) }
        try Self.credentialLock.withLock {
            // A sign-in that finished while Codex logged out is a newer login: keep it.
            let folders = fileNumber(home) == signedOutLogin ? [home] + leftovers : leftovers
            for folder in folders where manager.fileExists(atPath: folder.path) {
                do { try manager.removeItem(at: folder) } catch { throw Failure.removeFailed }
            }
        }
    }

    // MARK: Protocol

    private static func login(
        _ session: inout CodexAppServer.Session,
        loginTimeout: TimeInterval,
        requestTimeout: TimeInterval,
        onCode: @Sendable (DeviceCode) -> Void
    ) throws -> Account {
        try session.handshake()
        let started = try session.request("account/login/start", params: ["type": "chatgptDeviceCode"])
        guard let loginID = started["loginId"] as? String,
              let code = started["userCode"] as? String, !code.isEmpty,
              let link = (started["verificationUrl"] as? String).flatMap(URL.init(string:)) else {
            throw Failure.serverBroken
        }
        guard DeviceCode.isTrusted(link) else {
            try? session.notify("account/login/cancel", params: ["loginId": loginID])
            throw Failure.untrustedLink
        }
        let expiresAt = Date().addingTimeInterval(loginTimeout)
        onCode(DeviceCode(verificationURL: DeviceCode.devicePage, userCode: code, expiresAt: expiresAt))
        session.setTimeout(loginTimeout)
        let completed: [String: Any]
        do {
            completed = try waitForCompletion(&session, loginID: loginID)
        } catch {
            // Best effort: the process group is killed on the way out either way.
            try? session.notify("account/login/cancel", params: ["loginId": loginID])
            throw error
        }
        guard completed["success"] as? Bool == true else { throw Failure.rejected }
        session.setTimeout(requestTimeout)
        guard let account = account(from: try session.request("account/read", params: [:])) else {
            throw Failure.rejected
        }
        return account
    }

    private static func waitForCompletion(
        _ session: inout CodexAppServer.Session, loginID: String
    ) throws -> [String: Any] {
        while true {
            let params = try session.notification("account/login/completed")
            if let id = params["loginId"] as? String, id != loginID { continue }
            return params
        }
    }

    /// Only the plan is kept; every other field (email, ids, anything token-shaped) is dropped.
    static func account(from result: [String: Any]) -> Account? {
        guard let account = result["account"] as? [String: Any],
              account["type"] as? String == "chatgpt" else { return nil }
        return Account(plan: planName(account["planType"] as? String))
    }

    static func planName(_ raw: String?) -> String? {
        guard let raw, raw != "unknown", raw.count <= 40,
              raw.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
        return raw.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    // MARK: Plumbing

    private func binaryOrThrow() throws -> URL {
        guard let binary = resolve() else { throw Failure.missingCLI }
        return binary
    }

    /// The folder's file number: an installed login replaces `home` whole, so it changes.
    private func fileNumber(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? Int
    }

    private var stagingPrefix: String { "." + home.lastPathComponent + "-pending-" }

    /// A new 0700 sibling of `home`, unique to this attempt.
    private func prepareStaging() throws -> URL {
        let manager = FileManager.default
        let parent = home.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(stagingPrefix + UUID().uuidString, isDirectory: true)
        do {
            try manager.createDirectory(at: parent, withIntermediateDirectories: true)
            try manager.createDirectory(
                at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw Failure.storageFailed
        }
        return staging
    }

    /// Puts a successful login in place. An existing folder is swapped out in one rename and
    /// then deleted, so `home` is never missing or half-written.
    private func install(_ staging: URL) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: home.path) else {
            do { try manager.moveItem(at: staging, to: home) } catch { throw Failure.storageFailed }
            return
        }
        guard renamex_np(staging.path, home.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.storageFailed }
        // `staging` now holds the replaced login; the caller's defer deletes it, and sign-out
        // sweeps it if that delete fails.
    }

    /// Runs blocking session work off the cooperative pool and maps transport errors.
    private static func background<T: Sendable>(
        _ work: @escaping @Sendable (_ isCancelled: @escaping () -> Bool) throws -> T
    ) async throws -> T {
        let flag = CancelFlag()
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async {
                        continuation.resume(with: Result { try work { flag.isSet } })
                    }
                }
            } onCancel: {
                flag.set()
            }
        } catch let failure as Failure {
            throw failure
        } catch CodexAppServer.Failure.cancelled {
            throw Failure.cancelled
        } catch CodexAppServer.Failure.timeout {
            throw Failure.timedOut
        } catch {
            throw Failure.serverBroken
        }
    }
}

private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
