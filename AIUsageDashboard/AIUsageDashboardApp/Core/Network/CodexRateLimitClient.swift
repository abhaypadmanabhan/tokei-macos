import Foundation

/// A short-lived stdio probe. Authentication remains entirely inside the installed CLI.
public struct CodexRateLimitClient: Sendable {
    public struct Reading: Sendable {
        /// The hashed account, or nil: Codex sends `accountId` only when its backend supplies
        /// one. A CLI profile's reading without it is never attributed to an account.
        public let accountID: String?
        public let windows: [QuotaWindow]

        public init(accountID: String?, windows: [QuotaWindow]) {
            self.accountID = accountID
            self.windows = windows
        }
    }

    enum ProbeError: Error, Equatable {
        case missingBinary, timeout, oversizedOutput, invalidResponse, processExited, cancelled
    }

    public typealias Runner = @Sendable (URL, URL) async throws -> Data
    private let resolve: @Sendable () -> URL?
    private let run: Runner
    private let now: @Sendable () -> Date
    static let maximumOutputBytes = 1024 * 1024

    public init(
        resolveBinary: (@Sendable () -> URL?)? = nil,
        run: Runner? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.resolve = resolveBinary ?? { Self.resolveBinary() }
        self.run = run ?? { binary, root in
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result { try Self.runProcess(binary: binary, root: root) })
                }
            }
        }
        self.now = now
    }

    public func fetch(root: URL) async throws -> Reading {
        guard let binary = resolve() else { throw ProbeError.missingBinary }
        return try Self.decode(await run(binary, root), observedAt: now())
    }

    static func resolveBinary(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        systemPaths: [String] = ["/opt/homebrew/bin", "/usr/local/bin"]
    ) -> URL? {
        let manager = FileManager.default
        // Prefer the user's CLI over a stale global installation. Finder's PATH
        // often hides fnm/nvm; resolving known directories avoids a login shell.
        var directories = [".local/bin", ".npm-global/bin", ".bun/bin"].map {
            home.appendingPathComponent($0, isDirectory: true)
        }
        for (path, suffix) in [
            (".local/share/fnm/node-versions", "installation/bin"),
            (".nvm/versions/node", "bin")
        ] {
            let versions = (try? manager.contentsOfDirectory(
                at: home.appendingPathComponent(path), includingPropertiesForKeys: nil
            )) ?? []
            directories += versions.sorted {
                $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending
            }.map { $0.appendingPathComponent(suffix, isDirectory: true) }
        }
        directories += systemPaths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        return directories.map { $0.appendingPathComponent("codex") }
            .first { manager.isExecutableFile(atPath: $0.path) }
    }

    /// One deadline covers the handshake too, capped at five seconds.
    static func runProcess(binary: URL, root: URL, timeout: TimeInterval = 5) throws -> Data {
        try CodexAppServer.withSession(binary: binary, root: root, timeout: min(5, max(0, timeout))) { session in
            try session.handshake()
            let result = try session.request("account/rateLimits/read")
            // Re-serialising a non-finite number raises an Objective-C exception, which would
            // abort Tokei: a broken or planted `codex` must fail the probe, not the app.
            guard JSONSerialization.isValidJSONObject(result) else { throw ProbeError.invalidResponse }
            return try JSONSerialization.data(withJSONObject: result)
        }
    }

    static func decode(_ data: Data, observedAt: Date) throws -> Reading {
        guard data.count <= maximumOutputBytes,
              let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProbeError.invalidResponse
        }
        let accountID = (result["accountId"] as? String).flatMap { identity in
            identity.isEmpty ? nil : ProviderAccountNormalizer.stableID(providerID: .codex, quotaIdentity: identity)
        }
        let byID = result["rateLimitsByLimitId"] as? [String: [String: Any]]
        guard let limits = byID?["codex"] ?? result["rateLimits"] as? [String: Any],
              limits["limitId"] as? String == "codex" else {
            return Reading(accountID: accountID, windows: [])
        }
        let source = "Codex app-server account/rateLimits/read"
        var windows: [QuotaWindow] = []
        for position in ["primary", "secondary"] {
            guard let window = limits[position] as? [String: Any],
                  let used = number(window["usedPercent"]),
                  let minutes = number(window["windowDurationMins"]), minutes > 0,
                  minutes <= maximumWindowMinutes,
                  let type = windowType(minutes: minutes) else { continue }
            let percent = min(100, max(0, used))
            windows.append(QuotaWindow(
                providerID: .codex, type: type, used: percent, limit: 100, remaining: 100 - percent,
                resetAt: resetDate(number(window["resetsAt"]), observedAt: observedAt),
                confidence: .providerReported, source: source, observedAt: observedAt,
                windowDuration: minutes * 60
            ))
        }
        if let credits = limits["credits"] as? [String: Any], let balance = number(credits["balance"]),
           (0...maximumCreditCount).contains(balance) {
            windows.append(QuotaWindow(
                providerID: .codex, type: .credits, remaining: balance,
                confidence: .providerReported, source: source, label: "Purchasable credits",
                bucketKey: "credits", observedAt: observedAt
            ))
        }
        if let credits = result["rateLimitResetCredits"] as? [String: Any],
           let count = number(credits["availableCount"]), (0...maximumCreditCount).contains(count) {
            windows.append(QuotaWindow(
                providerID: .codex, type: .credits, remaining: count,
                confidence: .providerReported, source: source, label: "Reset bank",
                bucketKey: "reset_bank", observedAt: observedAt
            ))
        }
        return Reading(accountID: accountID, windows: windows)
    }

    /// Credit balances and reset counts render through `Int(...)`; a value this large is a
    /// broken response, never a real balance.
    private static let maximumCreditCount: Double = 1_000_000_000

    /// No real Codex window is longer than a year; anything larger is a broken response.
    private static let maximumWindowMinutes: Double = 366 * 24 * 60

    /// A reset epoch within 400 days of the reading, else unknown: an absurd value would
    /// otherwise reach `Int(interval)` in the countdown views and trap.
    private static func resetDate(_ epoch: Double?, observedAt: Date) -> Date? {
        guard let epoch, epoch > 0 else { return nil }
        let date = Date(timeIntervalSince1970: epoch)
        return date.timeIntervalSince(observedAt) <= 400 * 86_400 ? date : nil
    }

    private static func windowType(minutes: Double) -> QuotaWindowType? {
        if minutes <= 6 * 60 { return .session }
        if minutes >= 28 * 24 * 60 { return .monthly }
        if abs(minutes - 7 * 24 * 60) <= 24 * 60 { return .weekly }
        return nil
    }

    private static func number(_ value: Any?) -> Double? {
        let number = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
        return number.flatMap { $0.isFinite ? $0 : nil }
    }
}
