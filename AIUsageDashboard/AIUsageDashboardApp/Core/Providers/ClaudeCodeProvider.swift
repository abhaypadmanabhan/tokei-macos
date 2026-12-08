import Foundation

public actor ClaudeCodeProvider: UsageProvider, LocalLogProvider {
    public let id: ProviderID = .claudeCode
    public let displayName: String = "Claude Code"

    public let capabilities: ProviderCapabilities = [.localLog, .tokenUsage, .quota]

    private let fileManager: FileManager
    private let parser: ClaudeJSONLParser
    private let fixedAccounts: [ClaudeAccount]?
    private let discoveryHome: URL
    private let registeredDirectories: [URL]
    private let inheritedDirectory: URL?
    private let accountMetadataCache = ClaudeAccountMetadataCache()
    private let statusLine: ClaudeStatusLine
    private let now: @Sendable () -> Date

    /// Multi-account init. Claude Code supports several signed-in accounts on one machine
    /// (`CLAUDE_CONFIG_DIR`), each with its own logs and plan limits. Tokei used to
    /// read only `~/.claude` and present that one account's numbers as the whole picture.
    public init(
        fileManager: FileManager = .default,
        parser: ClaudeJSONLParser = .init(cacheURL: ClaudeJSONLParser.defaultCacheURL),
        accounts: [ClaudeAccount],
        discoveryHome: URL? = nil,
        registeredDirectories: [URL] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fileManager = fileManager
        self.parser = parser
        // Empty means dynamic discovery; a non-empty explicit list remains deterministic
        // fixture injection for tests.
        self.fixedAccounts = accounts.isEmpty ? nil : accounts
        self.discoveryHome = discoveryHome ?? fileManager.homeDirectoryForCurrentUser
        self.registeredDirectories = registeredDirectories
        self.inheritedDirectory = environment["CLAUDE_CONFIG_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        self.statusLine = ClaudeStatusLine(home: self.discoveryHome)
        self.now = now
    }

    /// Single-directory entry point for a caller with an explicit log root.
    public init(
        fileManager: FileManager = .default,
        parser: ClaudeJSONLParser = .init(cacheURL: ClaudeJSONLParser.defaultCacheURL),
        claudeDirectoryURL: URL? = nil
    ) {
        let home = fileManager.homeDirectoryForCurrentUser
        let directory = claudeDirectoryURL ?? home.appendingPathComponent(".claude", isDirectory: true)
        let account = ClaudeAccount(
            configDirectory: directory,
            accountUUID: ClaudeAccount.accountUUID(of: directory, fileManager: fileManager),
            home: home
        )
        self.init(
            fileManager: fileManager,
            parser: parser,
            accounts: [account]
        )
    }

    /// Installed when **any** config directory of any account exists — an account is an
    /// identity, not a directory, and its canonical directory is not guaranteed to be the one
    /// on disk. `discover()` lists `~/.claude` whether or not it exists (its identity is read
    /// from `~/.claude.json`, which sits outside it and survives `rm -rf ~/.claude`), and the
    /// default wins the canonical pick, so checking only the canonical reported "not
    /// installed" for a machine whose logs `fetchSnapshot()` was parsing correctly.
    public func detectAvailability() async -> ProviderAvailability {
        let accounts = currentAccounts()
        let installed = accounts.contains { account in
            account.configDirectories.contains { fileManager.fileExists(atPath: $0.path) }
        }
        return installed ? .installed : .notInstalled
    }

    public func authenticate() async throws -> AuthStatus {
        // Claude Code local logs do not require app-level authentication.
        .unknown
    }

    public func fetchSnapshot() async throws -> ProviderSnapshot {
        let accounts = currentAccounts()
        let fetchedAt = now()
        let multiAccount = accounts.count > 1

        var discoveries: [(account: ClaudeAccount, discovery: AccountDiscovery)] = []
        for account in accounts {
            discoveries.append((account, await discoverLogs(for: account, multiAccount: multiAccount)))
        }

        let parsedAccounts = await parser.parse(accountLogSources: discoveries.map {
            ClaudeJSONLParser.AccountLogSources(
                accountID: $0.account.id,
                logSources: $0.discovery.logs
            )
        })

        var results: [AccountFetch] = []
        for item in discoveries {
            guard let parsed = parsedAccounts.byAccountID[item.account.id] else { continue }
            results.append(fetchAccount(
                item.account,
                discovery: item.discovery,
                parsed: parsed,
                fetchedAt: fetchedAt
            ))
        }

        let accountUsages = results.map(\.usage)
        let perAccountUsage = results.map(\.parsed)
        var warnings = parsedAccounts.warnings + results.flatMap(\.warnings)

        let headline = AccountQuotaDecision.headline(
            among: accountUsages,
            providerID: id,
            now: fetchedAt
        )
        let quotaWindows = headline?.account.quotaWindows
            ?? Self.unavailableQuotaWindows(providerID: id)

        if warnings.isEmpty && quotaWindows.allSatisfy({ $0.confidence == .unavailable }) {
            warnings.append(ProviderWarning(message: "Local logs only; quotas unavailable", level: .info))
        }

        return ProviderSnapshot(
            providerID: id,
            displayName: displayName,
            authStatus: .unknown,
            quotaWindows: quotaWindows,
            todayUsage: UsageAggregation.sum(perAccountUsage.map(\.today)),
            weekUsage: UsageAggregation.sum(perAccountUsage.map(\.week)),
            monthUsage: UsageAggregation.sum(perAccountUsage.map(\.month)),
            lifetimeUsage: UsageAggregation.sum(perAccountUsage.map(\.lifetime)),
            costUsage: nil,
            warnings: warnings,
            lastSyncedAt: fetchedAt,
            dailyTotals: UsageAggregation.merge(perAccountUsage.map(\.dailyTotals)),
            hourlyTotals: UsageAggregation.merge(perAccountUsage.compactMap(\.hourlyTotals)),
            dailyModelUsage: UsageAggregation.mergeModels(perAccountUsage.map(\.dailyModelUsage)),
            accounts: accountUsages,
            // Internal/UI compatibility: ProviderSnapshot names the legacy account row id.
            // The public AgentSnapshot writer projects the stable accountID separately.
            headlineAccountID: headline?.account.id,
            dailyCacheReadTotals: UsageAggregation.merge(perAccountUsage.map(\.dailyCacheReadTotals))
        )
    }

    /// Everything one account contributes to the snapshot. Accounts are independent — the
    /// only thing the loop above does with these is concatenate them — so the per-account
    /// work is a function of the account, not 80 lines of accumulator bookkeeping.
    private struct AccountFetch {
        let usage: ProviderAccountUsage
        let parsed: ClaudeJSONLParser.AggregateUsage
        let warnings: [ProviderWarning]
    }

    private struct AccountDiscovery {
        let logs: [LogSource]
        let unreadableDirectories: [String]
        let warnings: [ProviderWarning]
    }

    /// This account's log files, plus what went wrong finding them.
    ///
    /// One account can own several config directories (the same Anthropic identity signed in
    /// from `~/.claude` and `~/.claude-account-2`, say). Its logs are the union of theirs,
    /// returned as one list so the parser dedupes a session copied between directories
    /// rather than counting it twice.
    private func discoverLogs(
        for account: ClaudeAccount,
        multiAccount: Bool
    ) async -> AccountDiscovery {
        var logs: [LogSource] = []
        // Directories this account owns that exist but refused to be read. They are the
        // difference between "this identity used 300 tokens" and "this identity used 300
        // tokens *that we could see*", so the row carries them and can say so.
        var unreadableDirectories: [String] = []
        var warnings: [ProviderWarning] = []

        for projectsDirectory in account.projectsDirectories {
            do {
                logs += try Self.logSources(in: projectsDirectory, id: id, fileManager: fileManager)
            } catch {
                // Name the directory when the account owns more than one, so two failures
                // under the same label stay distinguishable. A single-directory account
                // keeps the message it always had.
                let configDirectory = projectsDirectory.deletingLastPathComponent()
                let directory = account.configDirectories.count > 1
                    ? " in \(configDirectory.lastPathComponent)"
                    : ""
                // Absent is not broken: a directory that has never run a session has no
                // `projects` folder, and `discover()` always lists `~/.claude` whether or
                // not it exists — so warning here gave every machine that has never run
                // Claude Code a permanent "Failed to discover Claude logs" (which also
                // displaced the accurate "Local logs only; quotas unavailable"). Only a
                // directory that is there and refuses to be read leaves a hole worth
                // naming.
                guard !Self.isMissing(error) else { continue }
                warnings.append(ProviderWarning(
                    message: Self.prefixed(
                        "Failed to discover Claude logs\(directory): \(error.localizedDescription)",
                        account: account, multiAccount: multiAccount
                    ),
                    level: .warning
                ))
                if !unreadableDirectories.contains(configDirectory.path) {
                    unreadableDirectories.append(configDirectory.path)
                }
            }
        }

        return AccountDiscovery(
            logs: logs,
            unreadableDirectories: unreadableDirectories,
            warnings: warnings
        )
    }

    private func fetchAccount(
        _ account: ClaudeAccount,
        discovery: AccountDiscovery,
        parsed: ClaudeJSONLParser.AggregateUsage,
        fetchedAt: Date
    ) -> AccountFetch {
        let usesDefaultProfile = account.configDirectories.contains {
            $0.path == statusLine.configDirectory.path
        }
        let reading = usesDefaultProfile ? statusLine.reading(for: account.accountUUID) : nil
        let windows = reading?.quotaWindows(at: fetchedAt) ?? []
        let status: AccountQuotaStatus = windows.isEmpty ? .noQuotaSource : .eligible

        return AccountFetch(
            usage: ProviderAccountUsage(
                id: account.id,
                accountID: account.accountID,
                selector: account.selector(fileManager: fileManager),
                label: account.label,
                quotaWindows: windows.isEmpty ? Self.unavailableQuotaWindows(providerID: id) : windows,
                todayUsage: parsed.today,
                // The same daily series that goes into the provider-level merge, kept per
                // account so a surface can answer "which account is spending more" over time
                // instead of only right now.
                dailyTotals: parsed.dailyTotals,
                configDirectories: account.configDirectories.map(\.path),
                unreadableDirectories: discovery.unreadableDirectories,
                quotaStatus: status
            ),
            parsed: parsed,
            warnings: discovery.warnings + parsed.warnings
        )
    }

    /// Keeps cached timestamp buckets aligned with the effective calendar after a timezone
    /// change. The next refresh reparses unchanged files from their original timestamps.
    public func updateCalendar(_ calendar: Calendar) async {
        await parser.updateCalendar(calendar)
    }

    /// A path that is simply not there, as opposed to one that refused to be read. Both
    /// throw from `contentsOfDirectory`; only the second means an account's numbers are
    /// incomplete.
    private static func isMissing(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError
    }

    private static func prefixed(_ message: String, account: ClaudeAccount, multiAccount: Bool) -> String {
        multiAccount ? "[\(account.label)] \(message)" : message
    }

    /// Token totals sum across accounts — "how much work did I do on Claude" spans every
    /// account. A field stays `nil` only when *no* account reported it, so "unavailable"
    /// isn't silently turned into a zero.
    private static func sum(_ usages: [TokenUsage?]) -> TokenUsage? {
        let present = usages.compactMap { $0 }
        return present.isEmpty ? nil : UsageAggregation.sum(present)
    }

    /// Every account's log sources, unioned — callers (file watching, log counts) want all
    /// of them.
    ///
    /// Follows the `LocalLogProvider` partial-failure contract: one unreadable account is
    /// absorbed (the others' sessions are still worth watching), but if **every** account
    /// that actually exists fails, the first error is rethrown. Returning `[]` there would
    /// make a machine whose log directories are all broken look exactly like one that simply
    /// has no sessions yet — the regression introduced when this method started unioning
    /// with `try?`. `fetchSnapshot` does not go through here; it warns per account instead.
    ///
    /// An account whose `projects` directory does not exist is **absent, not broken**, and is
    /// skipped without counting as a failure. `ClaudeAccount.discover()` always manufactures
    /// the default `~/.claude` entry whether or not that directory exists, so on a machine
    /// that never installed Claude Code every account is synthetic — and Tokei tracks eight
    /// tools, so that is an ordinary state, not an error.
    public func discoverLogSources() async throws -> [LogSource] {
        let accounts = currentAccounts()
        var sources: [LogSource] = []
        var failures: [Error] = []
        var existingDirectories = 0
        // The unit here is the config directory, not the account: one identity can own
        // several, and one of them being broken says nothing about the others.
        for projectsDirectory in accounts.flatMap(\.projectsDirectories) {
            guard fileManager.fileExists(atPath: projectsDirectory.path) else { continue }
            existingDirectories += 1
            do {
                sources.append(contentsOf: try Self.logSources(
                    in: projectsDirectory, id: id, fileManager: fileManager
                ))
            } catch {
                failures.append(error)
            }
        }
        if let failure = failures.first, failures.count == existingDirectories {
            throw failure
        }
        return sources
    }

    private func currentAccounts() -> [ClaudeAccount] {
        fixedAccounts ?? ClaudeAccount.discover(
            home: discoveryHome,
            registeredRoots: registeredDirectories,
            inheritedRoot: inheritedDirectory,
            fileManager: fileManager,
            metadataCache: accountMetadataCache
        )
    }

    private static func logSources(
        in projectsDir: URL,
        id: ProviderID,
        fileManager: FileManager
    ) throws -> [LogSource] {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .contentModificationDateKey,
            .fileSizeKey,
            .fileResourceIdentifierKey
        ]
        // Validate the root first. `enumerator(at:)` returns nil for both an absent path and
        // a non-directory, but discovery must preserve the contract's absent-vs-broken error.
        _ = try fileManager.contentsOfDirectory(
            at: projectsDir,
            includingPropertiesForKeys: [.isDirectoryKey]
        )
        var enumerationError: Error?
        guard let enumerator = fileManager.enumerator(
            at: projectsDir,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            return []
        }

        var sources: [LogSource] = []
        for case let file as URL in enumerator where file.pathExtension == "jsonl" {
            let values = try file.resourceValues(forKeys: keys)
            guard values.isRegularFile == true else { continue }
            sources.append(LogSource(
                providerID: id,
                url: file,
                sessionID: file.deletingPathExtension().lastPathComponent,
                lastModified: values.contentModificationDate,
                fileSize: values.fileSize.map(UInt64.init),
                fileIdentifier: values.fileResourceIdentifier as? Data
            ))
        }
        if let enumerationError { throw enumerationError }

        return sources.sorted { $0.url.path < $1.url.path }
    }

    private static func unavailableQuotaWindows(providerID: ProviderID) -> [QuotaWindow] {
        [
            QuotaWindow(
                providerID: providerID,
                type: .session,
                used: nil,
                limit: nil,
                remaining: nil,
                resetAt: nil,
                confidence: .unavailable,
                source: "Claude session limits not available from local logs"
            ),
            QuotaWindow(
                providerID: providerID,
                type: .weekly,
                used: nil,
                limit: nil,
                remaining: nil,
                resetAt: nil,
                confidence: .unavailable,
                source: "Claude weekly limits not available from local logs"
            )
        ]
    }
}

extension ClaudeCodeProvider: CalendarAwareProvider {}

private extension ClaudeStatusReading {
    func quotaWindows(at now: Date) -> [QuotaWindow] {
        guard observedAt <= now, let current = rates.current(at: now) else { return [] }
        return [
            quotaWindow(current.fiveHour, type: .session, key: "five_hour",
                        duration: ClaudeStatusRates.fiveHours),
            quotaWindow(current.sevenDay, type: .weekly, key: "seven_day",
                        duration: ClaudeStatusRates.sevenDays)
        ].compactMap { $0 }
    }

    func quotaWindow(
        _ reading: ClaudeStatusWindow?, type: QuotaWindowType, key: String, duration: TimeInterval
    ) -> QuotaWindow? {
        guard let reading else { return nil }
        return QuotaWindow(
            providerID: .claudeCode, type: type, used: reading.usedPercentage,
            limit: 100, remaining: 100 - reading.usedPercentage,
            resetAt: Date(timeIntervalSince1970: reading.resetsAt),
            confidence: .providerReported, source: "Claude Code status line", bucketKey: key,
            observedAt: observedAt, windowDuration: duration
        )
    }
}
