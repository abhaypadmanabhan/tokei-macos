import XCTest
@testable import AIUsageDashboardCore

/// Claude Code combines local token logs without dropping individual account totals.
final class ClaudeMultiAccountProviderTests: XCTestCase {
    private var home: URL!

    override func setUp() {
        super.setUp()
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: home)
        super.tearDown()
    }

    // MARK: - Fixtures

    /// Creates `<home>/<name>/projects/proj/<session>.jsonl` with one assistant record.
    @discardableResult
    private func makeAccountDirectory(_ name: String, outputTokens: Int) throws -> ClaudeAccount {
        let dir = home.appendingPathComponent(name, isDirectory: true)
        let projectDir = dir.appendingPathComponent("projects/proj", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

        let record = """
        {"type":"assistant","timestamp":"\(ISO8601DateFormatter().string(from: Date()))",\
        "message":{"id":"msg_\(name)","model":"claude-opus-5",\
        "usage":{"input_tokens":1,"output_tokens":\(outputTokens)}}}
        """
        try Data(record.utf8).write(to: projectDir.appendingPathComponent("session.jsonl"))
        return ClaudeAccount(configDirectory: dir, home: home)
    }

    /// Writes the config JSON that names a directory's Anthropic identity — inside it
    /// (`CLAUDE_CONFIG_DIR` style) or beside it (`~/.claude.json`, the default account's,
    /// which is why it survives deleting `~/.claude`).
    private func writeIdentity(_ uuid: String, for name: String, inside: Bool) throws {
        let url = inside
            ? home.appendingPathComponent("\(name)/.claude.json")
            : home.appendingPathComponent("\(name).json")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(#"{"oauthAccount":{"accountUuid":"\#(uuid)"}}"#.utf8).write(to: url)
    }

    // MARK: - Tests

    func testEveryConfiguredAccountIsReportedSeparately() async throws {
        let base = try makeAccountDirectory(".claude", outputTokens: 100)
        let one = try makeAccountDirectory(".claude-account-1", outputTokens: 200)

        let provider = ClaudeCodeProvider(
            accounts: [base, one],
            discoveryHome: home
        )

        let snapshot = try await provider.fetchSnapshot()

        XCTAssertEqual(snapshot.accounts?.map(\.label), ["default", "account-1"])
    }

    func testTokenTotalsSumAcrossAccounts() async throws {
        let base = try makeAccountDirectory(".claude", outputTokens: 100)
        let one = try makeAccountDirectory(".claude-account-1", outputTokens: 200)

        let provider = ClaudeCodeProvider(
            accounts: [base, one],
            discoveryHome: home
        )

        let snapshot = try await provider.fetchSnapshot()

        // 100 + 200 output tokens, plus 1 input token each.
        XCTAssertEqual(snapshot.todayUsage.totalTokens, 302)
    }

    /// D14: copied history across two identities is provider history once, with one owner.
    func testD14_sameMessageInTwoIdentitiesCountedOnce() async throws {
        let base = try makeAccountDirectory(".claude", outputTokens: 100)
        let one = try makeAccountDirectory(".claude-account-1", outputTokens: 200)
        let shared = ClaudeFixtures.usageLine(
            id: "msg_shared_identity",
            output: 50,
            timestamp: ISO8601DateFormatter().string(from: Date())
        )
        for account in [base, one] {
            let sharedURL = account.projectsDirectories[0]
                .appendingPathComponent("proj/shared.jsonl")
            try Data(shared.utf8).write(to: sharedURL)
        }

        func provider(_ accounts: [ClaudeAccount]) -> ClaudeCodeProvider {
            ClaudeCodeProvider(
                accounts: accounts,
                discoveryHome: home
            )
        }

        let firstProvider = provider([base, one])
        let snapshot = try await firstProvider.fetchSnapshot()
        let accounts = try XCTUnwrap(snapshot.accounts)
        let accountTotal = accounts.compactMap(\.todayUsage.totalTokens).reduce(0, +)
        let byLabel = Dictionary(uniqueKeysWithValues: accounts.map { ($0.label, $0) })

        XCTAssertEqual(snapshot.todayUsage.totalTokens, 352, "shared 50 is counted once")
        XCTAssertEqual(accountTotal, snapshot.todayUsage.totalTokens, "account allocations are disjoint")
        XCTAssertEqual(byLabel["default"]?.todayUsage.totalTokens, 151)
        XCTAssertEqual(byLabel["account-1"]?.todayUsage.totalTokens, 201)
        let ambiguityWarning = try XCTUnwrap(snapshot.warnings.first {
            $0.message.localizedCaseInsensitiveContains("multiple accounts")
        })
        XCTAssertEqual(
            ambiguityWarning.message,
            "Claude history appeared in multiple accounts; 1 shared message was counted once "
                + "under .claude because its account path sorts first."
        )
        XCTAssertLessThanOrEqual(ambiguityWarning.message.count, 180)

        let warm = try await firstProvider.fetchSnapshot()
        XCTAssertEqual(warm.todayUsage.totalTokens, 352)

        let appendURL = one.projectsDirectories[0].appendingPathComponent("proj/session.jsonl")
        let handle = try FileHandle(forWritingTo: appendURL)
        handle.seekToEndOfFile()
        let appended = ClaudeFixtures.usageLine(
            id: "msg_appended_identity",
            output: 5,
            timestamp: ISO8601DateFormatter().string(from: Date())
        )
        handle.write(Data("\n\(appended)".utf8))
        handle.closeFile()
        let grown = try await firstProvider.fetchSnapshot()
        XCTAssertEqual(grown.todayUsage.totalTokens, 357)
        XCTAssertEqual(
            grown.accounts?.compactMap(\.todayUsage.totalTokens).reduce(0, +),
            grown.todayUsage.totalTokens
        )

        let reordered = try await provider([one, base]).fetchSnapshot()
        XCTAssertEqual(reordered.todayUsage.totalTokens, 357)
        let grownByLabel = Dictionary(uniqueKeysWithValues: try XCTUnwrap(grown.accounts).map {
            ($0.label, $0.todayUsage.totalTokens)
        })
        let reorderedByLabel = Dictionary(uniqueKeysWithValues: try XCTUnwrap(reordered.accounts).map {
            ($0.label, $0.todayUsage.totalTokens)
        })
        XCTAssertEqual(grownByLabel, reorderedByLabel, "ownership is stable when account order changes")
    }

    /// `discover()` lists `~/.claude` whether or not it exists, so a machine that has never
    /// run Claude Code hits this path on every refresh. A directory that is simply absent
    /// is not a failure worth a user-visible warning — and the warning displaced the
    /// accurate "Local logs only; quotas unavailable" that should be there instead.
    func testAbsentLogDirectoryProducesNoDiscoveryWarning() async throws {
        let missing = ClaudeAccount(
            configDirectory: home.appendingPathComponent(".claude-never-used", isDirectory: true),
            home: home
        )

        let provider = ClaudeCodeProvider(
            accounts: [missing],
            discoveryHome: home
        )

        let snapshot = try await provider.fetchSnapshot()

        XCTAssertFalse(
            snapshot.warnings.contains { $0.message.contains("Failed to discover Claude logs") },
            "an absent directory is not a discovery failure, got: \(snapshot.warnings.map(\.message))"
        )
        XCTAssertTrue(
            snapshot.warnings.contains { $0.message == "Local logs only; quotas unavailable" },
            "the accurate fallback must take the slot the bogus warning held"
        )
        XCTAssertEqual(snapshot.accounts?.first?.unreadableDirectories, [])
    }

    /// No usable reading anywhere means there is no headline account to name — the field
    /// must stay `nil` rather than pointing at an account whose gauge says nothing.
    func testHeadlineAccountIDIsNilWithoutAnyUsableReading() async throws {
        let base = try makeAccountDirectory(".claude", outputTokens: 10)
        let one = try makeAccountDirectory(".claude-account-1", outputTokens: 10)

        let provider = ClaudeCodeProvider(
            accounts: [base, one],
            discoveryHome: home
        )

        let snapshot = try await provider.fetchSnapshot()

        XCTAssertNil(snapshot.headlineAccountID)
    }

    // MARK: - One identity, several config directories

    /// An identity signed in from two config directories owns the work done in both. The
    /// merged account's total is the sum of its directories' logs — nothing dropped because
    /// only the canonical directory was read, nothing doubled because both were.
    func testMergedAccountTotalsTheLogsOfEveryDirectoryItOwns() async throws {
        try makeAccountDirectory(".claude", outputTokens: 100)
        try makeAccountDirectory(".claude-account-2", outputTokens: 200)
        let merged = ClaudeAccount(
            configDirectory: home.appendingPathComponent(".claude", isDirectory: true),
            additionalDirectories: [home.appendingPathComponent(".claude-account-2", isDirectory: true)],
            accountUUID: "uuid-a",
            home: home
        )

        let provider = ClaudeCodeProvider(
            accounts: [merged],
            discoveryHome: home
        )

        let snapshot = try await provider.fetchSnapshot()

        XCTAssertEqual(snapshot.accounts?.count, 1, "one identity is one row")
        // (100 + 1) + (200 + 1), from both directories, under the single merged account.
        XCTAssertEqual(snapshot.accounts?.first?.todayUsage.totalTokens, 302)
        XCTAssertEqual(snapshot.todayUsage.totalTokens, 302)
    }

    /// The same records reachable through two directories — a session copied between them —
    /// must be counted once. Both directories are parsed in a single call precisely so the
    /// parser's dedupe can see across them.
    func testRecordsPresentInTwoOfAnAccountsDirectoriesAreCountedOnce() async throws {
        try makeAccountDirectory(".claude", outputTokens: 100)
        // Byte-identical log, same message id: the dedupe key is shared.
        let copy = home.appendingPathComponent(".claude-account-2/projects/proj", isDirectory: true)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: home.appendingPathComponent(".claude/projects/proj/session.jsonl"),
            to: copy.appendingPathComponent("session.jsonl")
        )
        let merged = ClaudeAccount(
            configDirectory: home.appendingPathComponent(".claude", isDirectory: true),
            additionalDirectories: [home.appendingPathComponent(".claude-account-2", isDirectory: true)],
            accountUUID: "uuid-a",
            home: home
        )

        let provider = ClaudeCodeProvider(
            accounts: [merged],
            discoveryHome: home
        )

        let snapshot = try await provider.fetchSnapshot()

        XCTAssertEqual(snapshot.todayUsage.totalTokens, 101, "the shared record counts once, not twice")
    }

    /// The canonical directory of a merged identity is not guaranteed to exist: `discover()`
    /// always manufactures the `~/.claude` entry whether or not that directory is there, and
    /// identifies it from `~/.claude.json`, which lives *outside* `~/.claude` and survives
    /// `rm -rf ~/.claude`. When that identity matches a sibling that does exist, the synthetic
    /// directory wins the canonical pick — and an availability check that looks only at the
    /// canonical reports "not installed" for a machine whose logs this same provider is busy
    /// parsing. Availability is a property of the identity, so every directory it owns counts.
    func testAvailabilityIsInstalledWhenOnlyANonCanonicalDirectoryExists() async throws {
        try makeAccountDirectory(".claude-account-2", outputTokens: 100)
        try writeIdentity("uuid-x", for: ".claude", inside: false)
        try writeIdentity("uuid-x", for: ".claude-account-2", inside: true)

        let accounts = ClaudeAccount.discover(home: home)
        let provider = ClaudeCodeProvider(
            accounts: accounts,
            discoveryHome: home
        )

        XCTAssertEqual(accounts.count, 1, "one identity, two directories")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: accounts[0].configDirectory.path),
            "precondition: the canonical is the synthetic ~/.claude"
        )
        let availability = await provider.detectAvailability()
        XCTAssertEqual(availability, .installed)
        let snapshot = try await provider.fetchSnapshot()
        XCTAssertEqual(snapshot.todayUsage.totalTokens, 101, "and the logs really were read")
    }

    // MARK: - Per-account history

    /// The per-account daily series is the whole basis of "which account is spending more
    /// *over time*". It used to be computed and then thrown away in the provider-level merge,
    /// so each account must keep its own copy — and the merged total must still be the sum.
    func testEachAccountKeepsItsOwnDailySeries() async throws {
        let base = try makeAccountDirectory(".claude", outputTokens: 100)
        let one = try makeAccountDirectory(".claude-account-1", outputTokens: 200)

        let provider = ClaudeCodeProvider(
            accounts: [base, one],
            discoveryHome: home
        )

        let snapshot = try await provider.fetchSnapshot()

        let byLabel = Dictionary(
            uniqueKeysWithValues: (snapshot.accounts ?? []).map { ($0.label, $0) }
        )
        let today = Calendar.current.startOfDay(for: Date())
        XCTAssertEqual(byLabel["default"]?.dailyTotals?[today], 101)
        XCTAssertEqual(byLabel["account-1"]?.dailyTotals?[today], 201)
        XCTAssertEqual(snapshot.dailyTotals?[today], 302, "the provider-level series is still the merge")
    }

    /// A merged identity's row has to be able to say *which* directories folded into it —
    /// otherwise three config directories listing as two accounts looks like a bug.
    func testAMergedAccountReportsEveryDirectoryItOwns() async throws {
        try makeAccountDirectory(".claude", outputTokens: 100)
        try makeAccountDirectory(".claude-account-2", outputTokens: 200)
        let merged = ClaudeAccount(
            configDirectory: home.appendingPathComponent(".claude", isDirectory: true),
            additionalDirectories: [home.appendingPathComponent(".claude-account-2", isDirectory: true)],
            accountUUID: "uuid-a",
            home: home
        )

        let provider = ClaudeCodeProvider(
            accounts: [merged],
            discoveryHome: home
        )

        let snapshot = try await provider.fetchSnapshot()

        let directories = (snapshot.accounts?.first?.configDirectories ?? [])
            .map { URL(fileURLWithPath: $0).lastPathComponent }
        XCTAssertEqual(directories, [".claude", ".claude-account-2"])
    }

    /// A directory that exists but refuses to be read leaves a hole in the account's totals.
    /// The row has to be able to say so — a confident number that silently omits most of an
    /// identity's usage is exactly the failure this surface is meant to make visible.
    func testAnUnreadableDirectoryIsNamedOnTheAccount() async throws {
        try makeAccountDirectory(".claude", outputTokens: 100)
        try makeAccountDirectory(".claude-account-2", outputTokens: 200)
        let blocked = home.appendingPathComponent(".claude-account-2/projects", isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blocked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: blocked.path)
        }
        let merged = ClaudeAccount(
            configDirectory: home.appendingPathComponent(".claude", isDirectory: true),
            additionalDirectories: [home.appendingPathComponent(".claude-account-2", isDirectory: true)],
            accountUUID: "uuid-a",
            home: home
        )

        let provider = ClaudeCodeProvider(
            accounts: [merged],
            discoveryHome: home
        )

        let snapshot = try await provider.fetchSnapshot()
        let account = try XCTUnwrap(snapshot.accounts?.first)

        XCTAssertEqual(
            account.unreadableDirectories.map { URL(fileURLWithPath: $0).lastPathComponent },
            [".claude-account-2"]
        )
        XCTAssertEqual(account.todayUsage.totalTokens, 101, "and the readable directory still counts")
    }

    /// Absent is not broken. A directory that has simply never run a session has no `projects`
    /// folder, and marking that as unreadable would put a permanent warning on an ordinary
    /// machine — Tokei tracks eight tools and most of them are idle.
    func testAMissingProjectsDirectoryIsNotReportedAsUnreadable() async throws {
        try makeAccountDirectory(".claude", outputTokens: 100)
        let empty = home.appendingPathComponent(".claude-account-3", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let merged = ClaudeAccount(
            configDirectory: home.appendingPathComponent(".claude", isDirectory: true),
            additionalDirectories: [empty],
            accountUUID: "uuid-a",
            home: home
        )

        let provider = ClaudeCodeProvider(
            accounts: [merged],
            discoveryHome: home
        )

        let snapshot = try await provider.fetchSnapshot()

        XCTAssertEqual(snapshot.accounts?.first?.unreadableDirectories, [])
    }
}
