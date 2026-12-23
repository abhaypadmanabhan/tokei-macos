import Foundation

/// Surfaces the SuperGrok usage pool (shared by Grok chat, the Grok CLI and Cursor's Super
/// plan) from the Grok CLI's own billing call. Detection is the CLI's login file; the
/// network read is opt-in (`grokNetworkUsageEnabled`), like Cursor's and Claude's. The
/// provider never throws for a quota failure: it returns a snapshot with a plain warning.
public actor GrokProvider: UsageProvider, CalendarAwareProvider {
    public static let networkUsageEnabledKey = "grokNetworkUsageEnabled"

    public let id: ProviderID = .grok
    public let displayName: String = "Grok"

    public nonisolated var capabilities: ProviderCapabilities { [.localLog, .tokenUsage, .quota, .providerEndpoint] }

    private let fileManager: FileManager
    private let sessionsURL: URL
    private var calendar = Calendar.current
    private var cache = [URL: Session]()
    private let authFileURL: URL
    private let client: any GrokBillingClient
    private let now: @Sendable () -> Date
    private nonisolated let userDefaultsReader: ProviderUserDefaultsReader

    public init(
        fileManager: FileManager = .default,
        grokHome: URL? = nil,
        client: (any GrokBillingClient)? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        userDefaults: UserDefaults = .standard
    ) {
        let home = grokHome ?? GrokBillingClientImpl.defaultGrokHome()
        self.fileManager = fileManager
        self.sessionsURL = home.appendingPathComponent("sessions", isDirectory: true)
        self.authFileURL = home.appendingPathComponent("auth.json")
        self.client = client ?? GrokBillingClientImpl(
            grokHome: home,
            refresher: grokHome == nil ? CLIGrokLoginRefresher() : NoopGrokLoginRefresher(),
            now: now
        )
        self.now = now
        self.userDefaultsReader = ProviderUserDefaultsReader(userDefaults)
    }

    public func detectAvailability() async -> ProviderAvailability {
        fileManager.fileExists(atPath: authFileURL.path) || fileManager.fileExists(atPath: sessionsURL.path)
            ? .installed : .notInstalled
    }

    public func authenticate() async throws -> AuthStatus {
        fileManager.fileExists(atPath: authFileURL.path) ? .authenticated : .unauthenticated
    }

    public func fetchSnapshot() async throws -> ProviderSnapshot {
        guard fileManager.fileExists(atPath: authFileURL.path) else {
            return snapshot(.unauthenticated, warnings: [Self.notSignedIn],
                state: QuotaFetchState(status: .noQuotaSource))
        }
        guard userDefaultsReader.bool(forKey: Self.networkUsageEnabledKey) else {
            return snapshot(.authenticated, warnings: [ProviderWarning(
                message: "Grok online quota is off. Turn it on in Settings to show the "
                    + "\(SharedQuotaPool.superGrokLabel).", level: .info
            )])
        }
        do {
            let body = try await client.fetchBilling()
            guard let summary = GrokBillingSummary.decode(body) else {
                return snapshot(.authenticated, warnings: [ProviderWarning(
                    message: Self.noReading, level: .warning
                )])
            }
            var warnings: [ProviderWarning] = []
            if summary.isUnifiedPool == nil {
                warnings.append(ProviderWarning(message: SharedQuotaPool.unknownGrokFamilyNotice, level: .info))
            }
            if let tier = summary.subscriptionTier {
                warnings.append(ProviderWarning(message: "Plan: \(tier)", level: .info))
            }
            let windows = summary.quotaWindows(observedAt: now())
            if windows.isEmpty {
                warnings.append(ProviderWarning(message: Self.noReading, level: .warning))
            }
            return snapshot(.authenticated, windows: windows, warnings: warnings,
                state: QuotaFetchState(status: windows.isEmpty ? .noQuotaSource : .eligible))
        } catch GrokBillingError.notSignedIn {
            return snapshot(.unauthenticated, warnings: [Self.notSignedIn],
                state: QuotaFetchState(status: .expiredCredentials))
        } catch GrokBillingError.loginExpired {
            return snapshot(.unauthenticated, warnings: [ProviderWarning(
                message: "Grok CLI sign-in has expired. Run `grok` once to refresh it.", level: .warning
            )], state: QuotaFetchState(status: .expiredCredentials))
        } catch {
            let detail = (error as? GrokBillingError)?.localizedDescription ?? "Could not read usage right now."
            return snapshot(.authenticated, warnings: [ProviderWarning(
                message: "Grok usage request failed: \(detail)", level: .warning
            )], state: QuotaFetchState(error: error, now: now()))
        }
    }

    private static let noReading = "Grok usage returned no credit usage reading."

    private static let notSignedIn = ProviderWarning(
        message: "Grok CLI isn't signed in on this Mac. Run `grok login` to show the "
            + "\(SharedQuotaPool.superGrokLabel).", level: .info
    )

    private func snapshot(
        _ authStatus: AuthStatus, windows: [QuotaWindow] = [], warnings: [ProviderWarning],
        state: QuotaFetchState = QuotaFetchState()
    ) -> ProviderSnapshot {
        let reference = now()
        let (local, reads) = localUsage(at: reference)
        return ProviderSnapshot(
            providerID: id, displayName: displayName, authStatus: authStatus, quotaWindows: windows,
            todayUsage: local?.today ?? .unavailable, weekUsage: local?.week ?? .unavailable,
            monthUsage: local?.month, lifetimeUsage: local?.lifetime, warnings: warnings, lastSyncedAt: reference,
            dailyTotals: local?.dailyTotals, hourlyTotals: local?.hourlyTotals,
            accounts: [state.account(provider: id, windows: windows, today: local?.today ?? .unavailable)],
            dailyCacheReadTotals: reads
        )
    }

    public func updateCalendar(_ calendar: Calendar) async {
        self.calendar = calendar
    }

    // Only completed turns carry billed token counts. Never infer quota from local logs.
    private struct Turn {
        let date: Date
        let usage: TokenUsage

        init?(_ line: Data) {
            guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  event["method"] as? String == "_x.ai/session/update",
                  let seconds = CheckedNumericConversion.integer(event["timestamp"]),
                  seconds > 0, seconds < 253_402_300_800,
                  let params = event["params"] as? [String: Any],
                  let update = params["update"] as? [String: Any],
                  update["sessionUpdate"] as? String == "turn_completed",
                  let counts = update["usage"] as? [String: Any],
                  let input = CheckedNumericConversion.integer(counts["inputTokens"]),
                  let output = CheckedNumericConversion.integer(counts["outputTokens"]),
                  let reads = CheckedNumericConversion.tokenCount(counts["cachedReadTokens"]),
                  let writes = CheckedNumericConversion.tokenCount(counts["cacheCreationTokens"]),
                  let reasoning = CheckedNumericConversion.tokenCount(counts["reasoningTokens"]),
                  input >= reads, input - reads >= writes, output >= reasoning else { return nil }

            date = Date(timeIntervalSince1970: TimeInterval(seconds))
            // Grok includes cache reads in input and reasoning in output.
            usage = TokenUsage(
                inputTokens: input - reads - writes, outputTokens: output - reasoning,
                cacheReadTokens: reads, cacheCreationTokens: writes,
                reasoningTokens: reasoning, confidence: .localParsed
            )
        }
    }

    private struct Session {
        let fingerprint: LocalUsageFileFingerprint
        let turns: [Turn]
    }

    private func readTurns(_ url: URL) throws -> [Turn] {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var turns = [Turn]()
        var pending = Data()
        var discarding = false
        let marker = Data("turn_completed".utf8)
        let newline = Data([0x0A])
        while let block = try file.read(upToCount: 128 * 1024), !block.isEmpty {
            pending.append(block)
            while let end = pending.range(of: newline) {
                let line = pending[..<end.lowerBound]
                if !discarding, line.count <= JSONLRecordFraming.maximumRecordBytes,
                   line.range(of: marker) != nil, let turn = Turn(line) {
                    turns.append(turn)
                }
                pending = pending[end.upperBound...]
                discarding = false
            }
            if pending.count > JSONLRecordFraming.maximumRecordBytes {
                pending.removeAll()
                discarding = true
            }
        }
        if !discarding, let turn = Turn(pending) { turns.append(turn) }
        return turns
    }

    private func localUsage(at reference: Date) -> (WindowedTokenUsage?, [Date: Int]?) {
        var active = [URL: Session]()
        var history = UsageWindows(calendar: calendar, referenceDate: reference)
        var reads = [Date: Int]()
        guard let entries = fileManager.enumerator(
            at: sessionsURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return (nil, nil) }
        for case let file as URL in entries where file.lastPathComponent == "updates.jsonl" {
            guard let fingerprint = try? LocalUsageFileFingerprint.read(file) else { continue }
            if let cached = cache[file], cached.fingerprint == fingerprint {
                active[file] = cached
            } else if let turns = try? readTurns(file) {
                active[file] = Session(fingerprint: fingerprint, turns: turns)
            }
            for turn in active[file]?.turns ?? [] where turn.date <= reference {
                history.accumulate(turn.usage, timestamp: turn.date, dailyTotal: turn.usage.totalTokens ?? 0)
                let day = calendar.startOfDay(for: turn.date)
                reads[day] = TokenArithmetic.adding(reads[day, default: 0], turn.usage.cacheReadTokens ?? 0)
            }
        }
        cache = active
        return reads.isEmpty ? (nil, nil) : (history.snapshot(), reads)
    }
}
