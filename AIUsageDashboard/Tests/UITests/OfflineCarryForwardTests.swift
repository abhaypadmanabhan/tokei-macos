import XCTest
@testable import AIUsageDashboardCore

/// Issue #96 review round 1: an offline sync keeps the last numbers and their age, failing
/// rows stay reachable, the Quota lens empties when nothing has a source, a 401 asks for a
/// sign-in, and the sign-in step names the failing profile.
final class OfflineCarryForwardTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func good(syncedAt: Date) -> ProviderSnapshot {
        let window = QuotaWindow(providerID: .cursor, type: .monthly, used: 40, limit: 100, remaining: 60,
                                 resetAt: Self.now.addingTimeInterval(86_400), confidence: .providerReported,
                                 source: "fixture", observedAt: syncedAt)
        return ProviderSnapshot(
            providerID: .cursor, displayName: "Cursor", authStatus: .authenticated, quotaWindows: [window],
            todayUsage: TokenUsage(inputTokens: 800_000, outputTokens: 200_000, confidence: .exact),
            weekUsage: .unavailable, lastSyncedAt: syncedAt,
            accounts: [ProviderAccountUsage(id: "c", label: "Cursor", quotaWindows: [window],
                                            todayUsage: .unavailable, quotaStatus: .eligible)]
        )
    }

    private func thrown() -> ProviderSnapshot {
        ProviderSnapshot(providerID: .cursor, displayName: "Cursor", authStatus: .error,
                         todayUsage: .unavailable, weekUsage: .unavailable,
                         warnings: [ProviderWarning(message: "Sync error: offline", level: .error)])
    }

    // MARK: Offline sync

    func testASyncThatThrewKeepsTheLastNumbersMarkedUnreachable() throws {
        let earlier = Self.now.addingTimeInterval(-1800)
        // The fixture's `now` is midnight in California: judge "today" in UTC, where both
        // times fall on one day.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let merged = SyncErrorCarryForward.merge(refreshed: [thrown()], previous: [good(syncedAt: earlier)],
                                                 now: Self.now, calendar: utc)
        let cursor = try XCTUnwrap(merged.first)
        XCTAssertEqual(cursor.todayUsage.totalTokens, 1_000_000, "the count keeps its last value")
        XCTAssertEqual(cursor.quotaWindows.count, 1)
        XCTAssertEqual(cursor.lastSyncedAt, earlier, "the carried numbers keep their own age")
        XCTAssertEqual(cursor.accounts?.first?.quotaStatus, .requestFailed)
        XCTAssertEqual(ProviderStatusLine.line(for: cursor, now: Self.now)?.text, "Couldn't reach Cursor")
        let dataAt = SavedAgeCopy.dataAt(lastSyncedAt: Self.now, snapshots: merged)
        XCTAssertEqual(dataAt, earlier, "an offline sync never marks the numbers fresh")
        XCTAssertTrue(SavedAgeCopy.isStale(dataAt: dataAt, now: Self.now, refreshWindow: 300))
    }

    func testASyncThatThrewWithNothingSavedStaysAnError() {
        let merged = SyncErrorCarryForward.merge(refreshed: [thrown()], previous: [], now: Self.now)
        XCTAssertEqual(merged.first?.todayUsage.totalTokens, nil)
        XCTAssertEqual(merged.first?.authStatus, .error)
    }

    /// Through the real engine: the second sync throws, and what it publishes and saves (what
    /// an offline relaunch shows first) still has the count.
    func testTheEngineSavesTheCarriedNumbersForTheNextLaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        // The engine judges "today" by the real clock, so the first sync is a moment ago.
        let syncedAt = Date().addingTimeInterval(-1)
        let provider = GoesOffline(first: good(syncedAt: syncedAt))
        let store = UsageStore(directory: root)
        let engine = SyncEngine(registry: ProviderRegistry(providers: [provider]), store: store,
                                quotaSeriesStore: QuotaSeriesStore(directory: root),
                                agentSnapshotWriter: AgentSnapshotWriter(directory: root),
                                watcher: FileWatcher(paths: []), evaluateThresholds: { _ in })
        _ = await engine.refreshFromUser()
        let offline = await engine.refreshFromUser()
        XCTAssertEqual(offline.first?.todayUsage.totalTokens, 1_000_000)
        let saved = await UsageStore(directory: root).allSnapshots()
        XCTAssertEqual(saved.first?.todayUsage.totalTokens, 1_000_000)
        XCTAssertEqual(saved.first?.lastSyncedAt, syncedAt)
    }

    // MARK: Rows and the empty lens

    func testHealthyRowsNeverPushAFailingRowOffTheList() {
        let ranked = ["a", "b", "c", "failing"]
        XCTAssertEqual(StatusRows.keepingFailures(ranked, limit: 3) { $0 == "failing" }, ["a", "b", "c", "failing"])
        XCTAssertEqual(StatusRows.keepingFailures(ranked, limit: 3) { _ in false }, ["a", "b", "c"])
    }

    func testTheQuotaLensEmptiesWhenNothingHasASource() {
        XCTAssertTrue(QuotaGap.lensIsEmpty([(gap: .networkOff, hasStatus: false),
                                            (gap: .noSource, hasStatus: false)]))
        XCTAssertTrue(QuotaGap.lensIsEmpty([]))
        XCTAssertFalse(QuotaGap.lensIsEmpty([(gap: .networkOff, hasStatus: false), (gap: nil, hasStatus: false)]))
        XCTAssertFalse(QuotaGap.lensIsEmpty([(gap: .noSource, hasStatus: true)]), "a failing row stays")
    }

    // MARK: Sign-in

    func testARejectedClaudeCredentialAsksForASignIn() {
        let status = ClaudeCodeProvider.quotaStatus(for: ClaudeUsageError.unauthorized).status
        XCTAssertEqual(status, .expiredCredentials)
        let line = ProviderStatusLine.line(statuses: [.expiredCredentials], provider: "Claude Code", retryAt: nil)
        XCTAssertEqual(line, ProviderStatusLine(text: "Sign in again", action: .openSetup))
    }

    func testTheSignInStepNamesTheFailingProfile() {
        let home = "/Users/someone"
        XCTAssertEqual(SignInSteps.text(for: .claudeCode, configDirectory: "/Users/someone/.claude-work", home: home),
                       "Sign in again: run CLAUDE_CONFIG_DIR=~/.claude-work claude in Terminal "
                       + "and type /login, then Retry.")
        XCTAssertEqual(SignInSteps.text(for: .claudeCode, configDirectory: "/Users/someone/.claude", home: home),
                       "Sign in again: run claude in Terminal and type /login, then Retry.")
        let account = ProviderAccountUsage(id: "w", label: "Work", quotaWindows: [], todayUsage: .unavailable,
                                           configDirectories: ["/Users/someone/.claude-work"],
                                           quotaStatus: .expiredCredentials)
        let snapshot = ProviderSnapshot(providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
                                        todayUsage: .unavailable, weekUsage: .unavailable, accounts: [account])
        XCTAssertEqual(SignInSteps.failingDirectory(in: snapshot), "/Users/someone/.claude-work")
    }

    // MARK: Saved caches from before the retry deadline existed

    func testAnOlderSavedAccountWithoutARetryDeadlineStillDecodes() throws {
        let json = Data((#"{"id":"a","label":"Claude","quotaWindows":[],"#
            + #""todayUsage":{"confidence":"unavailable"},"quotaStatus":"cooldown"}"#).utf8)
        let account = try JSONDecoder().decode(ProviderAccountUsage.self, from: json)
        XCTAssertEqual(account.quotaStatus, .cooldown)
        XCTAssertNil(account.quotaRetryAt)
    }
}

/// Answers once, then throws like an offline provider.
private actor GoesOffline: UsageProvider {
    nonisolated let id: ProviderID = .cursor
    nonisolated let displayName = "Cursor"
    nonisolated let capabilities: ProviderCapabilities = [.quota]
    private var first: ProviderSnapshot?
    init(first: ProviderSnapshot) { self.first = first }
    func detectAvailability() async -> ProviderAvailability { .installed }
    func authenticate() async throws -> AuthStatus { .authenticated }
    func fetchSnapshot() async throws -> ProviderSnapshot {
        guard let snapshot = first else { throw URLError(.notConnectedToInternet) }
        first = nil
        return snapshot
    }
}

/// Issue #96 review round 2: quoted profile paths, carried readings marked as replays, a
/// carried "today" dropped after midnight, paused rows kept, honest data age, Claude's own
/// cooldown deadline, and the focused setup once a Retry signs in.
extension OfflineCarryForwardTests {
    func testAProfilePathIsOneQuotedShellWord() {
        let home = "/Users/someone"
        XCTAssertEqual(SignInSteps.text(for: .claudeCode, configDirectory: "/Users/someone/My Claude", home: home),
                       "Sign in again: run CLAUDE_CONFIG_DIR=~/'My Claude' claude in Terminal "
                       + "and type /login, then Retry.")
        XCTAssertEqual(SignInSteps.text(for: .codex, configDirectory: "/tmp/x$(rm -rf ~)'y", home: home),
                       "Sign in again: run CODEX_HOME='/tmp/x$(rm -rf ~)'\\''y' codex login in Terminal, then Retry.")
    }

    func testACarriedQuotaIsTheProvidersLastReadingNotALiveOne() throws {
        let earlier = Self.now.addingTimeInterval(-1800)
        let merged = SyncErrorCarryForward.merge(refreshed: [thrownSnapshot()], previous: [goodSnapshot(earlier)],
                                                 now: Self.now)
        let cursor = try XCTUnwrap(merged.first)
        XCTAssertEqual(cursor.quotaWindows.map(\.confidence), [.estimated])
        XCTAssertEqual(cursor.accounts?.first?.quotaWindows.map(\.confidence), [.estimated])
        XCTAssertEqual(cursor.quotaWindows.first?.observedAt, earlier, "the reading keeps its own time")
    }

    func testACarriedTodayCountFromBeforeMidnightIsDropped() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let midnight = calendar.startOfDay(for: Self.now)
        let yesterday = midnight.addingTimeInterval(-600)
        let afterMidnight = midnight.addingTimeInterval(600)
        let merged = SyncErrorCarryForward.merge(refreshed: [thrownSnapshot()], previous: [goodSnapshot(yesterday)],
                                                 now: afterMidnight, calendar: calendar)
        XCTAssertNil(merged.first?.todayUsage.totalTokens, "yesterday's count is not today's")
        let sameDay = SyncErrorCarryForward.merge(refreshed: [thrownSnapshot()], previous: [goodSnapshot(midnight)],
                                                  now: afterMidnight, calendar: calendar)
        XCTAssertEqual(sameDay.first?.todayUsage.totalTokens, 1_000_000)
    }

    func testAPausedRowStaysListedAndKeepsTheQuotaLensOpen() {
        let ranked = ["a", "b", "c", "paused"]
        XCTAssertEqual(StatusRows.keepingFailures(ranked, limit: 3) { $0 == "paused" }, ["a", "b", "c", "paused"])
        XCTAssertFalse(QuotaGap.lensIsEmpty([(gap: .noSource, hasStatus: true)]), "a pause with no gauge stays")
    }

    func testATargetedSyncKeepsTheUntouchedProvidersAge() {
        let old = Self.now.addingTimeInterval(-3600)
        let fresh = goodSnapshot(Self.now)
        let untouched = ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
                                         todayUsage: .unavailable, weekUsage: .unavailable, lastSyncedAt: old)
        XCTAssertEqual(SavedAgeCopy.dataAt(lastSyncedAt: Self.now, snapshots: [fresh, untouched]), old)
        XCTAssertEqual(SavedAgeCopy.dataAt(lastSyncedAt: Self.now, snapshots: [fresh]), Self.now)
    }

    func testClaudesNamedCooldownHoldsRetriesOnlyUntilItsDeadline() {
        let attempted = Self.now
        let until = attempted.addingTimeInterval(120)
        let failed: (date: Date, error: Error) = (attempted, ClaudeUsageError.cooldownActive(until: until))
        XCTAssertTrue(ClaudeCodeProvider.holdsRetry(failed, now: attempted.addingTimeInterval(60)))
        XCTAssertFalse(ClaudeCodeProvider.holdsRetry(failed, now: attempted.addingTimeInterval(180)),
                       "the pause on screen ended, so the next sync asks again")
        let unnamed: (date: Date, error: Error) = (attempted, ClaudeUsageError.httpStatus(500))
        XCTAssertTrue(ClaudeCodeProvider.holdsRetry(unnamed, now: attempted.addingTimeInterval(180)))
    }

    func testTheFocusedSetupSaysSignedInOnceARetryReadsAgain() {
        let expired = ProviderAccountUsage(id: "a", label: "Claude", quotaWindows: [], todayUsage: .unavailable,
                                           quotaStatus: .expiredCredentials)
        let eligible = ProviderAccountUsage(id: "a", label: "Claude", quotaWindows: [], todayUsage: .unavailable,
                                            quotaStatus: .eligible)
        func snapshot(_ account: ProviderAccountUsage) -> ProviderSnapshot {
            ProviderSnapshot(providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
                             todayUsage: .unavailable, weekUsage: .unavailable, accounts: [account])
        }
        let before = SignInSteps.focusedLine(for: .claudeCode, name: "Claude Code", snapshot: snapshot(expired))
        XCTAssertEqual(before?.needsRetry, true)
        XCTAssertEqual(before?.text.hasPrefix("Sign in again"), true)
        let after = SignInSteps.focusedLine(for: .claudeCode, name: "Claude Code", snapshot: snapshot(eligible))
        XCTAssertEqual(after?.text, "Signed in. Claude Code is reading quota again.")
        XCTAssertEqual(after?.needsRetry, false)
    }

    private func goodSnapshot(_ syncedAt: Date) -> ProviderSnapshot {
        let window = QuotaWindow(providerID: .cursor, type: .monthly, used: 40, limit: 100, remaining: 60,
                                 resetAt: Self.now.addingTimeInterval(86_400), confidence: .providerReported,
                                 source: "fixture", observedAt: syncedAt)
        return ProviderSnapshot(
            providerID: .cursor, displayName: "Cursor", authStatus: .authenticated, quotaWindows: [window],
            todayUsage: TokenUsage(inputTokens: 800_000, outputTokens: 200_000, confidence: .exact),
            weekUsage: .unavailable, lastSyncedAt: syncedAt,
            accounts: [ProviderAccountUsage(id: "c", label: "Cursor", quotaWindows: [window],
                                            todayUsage: .unavailable, quotaStatus: .eligible)]
        )
    }

    private func thrownSnapshot() -> ProviderSnapshot {
        ProviderSnapshot(providerID: .cursor, displayName: "Cursor", authStatus: .error,
                         todayUsage: .unavailable, weekUsage: .unavailable,
                         warnings: [ProviderWarning(message: "Sync error: offline", level: .error)])
    }
}
