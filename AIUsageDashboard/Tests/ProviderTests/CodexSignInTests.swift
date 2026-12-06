import XCTest
@testable import AIUsageDashboardCore

/// Every test drives a stub `codex app-server` (a shell script speaking JSON-RPC lines).
/// No test signs in with a real account.
final class CodexSignInTests: XCTestCase {
    private var directory: URL!
    private var home: URL { directory.appendingPathComponent("codex-home", isDirectory: true) }
    /// A JWT-shaped fake, assembled at runtime so the repo's secret scan sees no literal.
    private let fakeJWT = ["eyJ" + "hbGciOiJub25lIn0", "eyJ" + "zdWIiOiJmaXh0dXJlIn0", "Zml4dHVyZS1zaWduYXR1cmU"]
        .joined(separator: ".")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        try? FileManager.default.removeItem(at: directory)
    }

    /// Staging folders left next to `home`; a finished attempt leaves none.
    private var leftovers: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.contains("pending") }
    }

    private func stub(_ body: String, loginTimeout: TimeInterval = 1) throws -> CodexSignIn {
        let binary = directory.appendingPathComponent("codex")
        // JSONSerialization escapes "/" and does not fix key order, so each pattern checks one fact.
        let script = """
        #!/bin/sh
        [ "$1" = "app-server" ] || exit 7
        case "$CODEX_HOME" in "\(home.path)"|"\(directory.path)/.codex-home-pending-"*) ;; *) exit 8 ;; esac
        read -r line
        case "$line" in *initialize*) ;; *) exit 1 ;; esac
        printf '%s\\n' '{"id":1,"result":{}}'
        read -r line
        \(body)
        """
        try Data(script.utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        return CodexSignIn(home: home, resolveBinary: { binary }, loginTimeout: loginTimeout)
    }

    private let started = """
    read -r line
    case "$line" in *login*start*) ;; *) exit 2 ;; esac
    case "$line" in *chatgptDeviceCode*) ;; *) exit 2 ;; esac
    printf '%s' '{"id":2,"result":{"type":"chatgptDeviceCode","loginId":"L1",'
    printf '%s\\n' '"verificationUrl":"https://auth.openai.com/codex/device","userCode":"ABCD-1234"}}'
    """

    private var accountRead: String {
        """
        read -r line
        case "$line" in *account*read*) ;; *) exit 3 ;; esac
        printf '%s' '{"id":3,"result":{"account":{"type":"chatgpt","email":"fixture@example.com",'
        printf '%s\\n' '"planType":"pro","accessToken":"\(fakeJWT)"},"requiresOpenaiAuth":true}}'
        """
    }

    func testDeviceCodeLoginReportsCodeThenPlanInTokeiOwnedHome() async throws {
        let signIn = try stub("""
        \(started)
        printf '%s\\n' '{"method":"account/rateLimits/updated","params":{}}'
        printf '%s\\n' '{"method":"account/login/completed","params":{"loginId":"other","success":false}}'
        printf '%s\\n' '{"method":"account/login/completed","params":{"loginId":"L1","success":true,"error":null}}'
        \(accountRead)
        while :; do sleep 1; done
        """)
        let codes = Codes()
        let account = try await signIn.signIn { codes.append($0) }
        XCTAssertEqual(account, CodexSignIn.Account(plan: "Pro"))
        XCTAssertEqual(account.label, "Signed in with ChatGPT (Pro)")
        XCTAssertEqual(codes.values.map(\.verificationURL), [URL(string: "https://auth.openai.com/codex/device")!])
        XCTAssertEqual(codes.values.map(\.userCode), ["ABCD-1234"])
        let expiry = try XCTUnwrap(codes.values.first?.expiresAt.timeIntervalSinceNow)
        XCTAssertGreaterThan(expiry, 0)
        XCTAssertLessThanOrEqual(expiry, 1)
        let mode = try FileManager.default.attributesOfItem(atPath: home.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700)
        XCTAssertEqual(leftovers, [])
        // Only the plan survives: no token, email or id reaches anything Tokei keeps or shows.
        let surfaces = [String(describing: account), account.label, String(reflecting: account)]
        for surface in surfaces {
            XCTAssertFalse(surface.contains("eyJ"), surface)
            XCTAssertFalse(surface.contains("fixture@example.com"), surface)
        }
    }

    func testRejectedLoginFailsInPlainWordsAndRemovesHome() async throws {
        let signIn = try stub("""
        \(started)
        printf '%s\\n' '{"method":"account/login/completed","params":{"loginId":"L1","success":false,"error":"denied"}}'
        while :; do sleep 1; done
        """)
        await assertFailure(.rejected) { _ = try await signIn.signIn { _ in } }
        XCTAssertEqual(CodexSignIn.Failure.rejected.message, "ChatGPT did not accept the sign-in. Try again.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.path))
        XCTAssertEqual(leftovers, [])
    }

    func testOnlyChatGPTsOwnDevicePageIsOpened() async throws {
        let foreign = try stub("""
        read -r line
        printf '%s' '{"id":2,"result":{"type":"chatgptDeviceCode","loginId":"L1",'
        printf '%s\\n' '"verificationUrl":"https://example.com/codex/device","userCode":"X"}}'
        while :; do sleep 1; done
        """)
        await assertFailure(.untrustedLink) { _ = try await foreign.signIn { _ in XCTFail("Shown") } }
        XCTAssertNotNil(CodexSignIn.Failure.untrustedLink.message)
        XCTAssertTrue(CodexSignIn.DeviceCode.isTrusted(URL(string: "https://auth.openai.com/codex/device")!))
        let untrusted = [
            "http://auth.openai.com/codex/device", "https://auth.openai.com.evil.example/codex/device",
            "https://evil.example/auth.openai.com/codex/", "https://x@auth.openai.com/codex/device",
            "https://auth.openai.com:8443/codex/device", "https://auth.openai.com/oauth/authorize",
            "https://chatgpt.com/codex/device"
        ]
        for link in untrusted { XCTAssertFalse(CodexSignIn.DeviceCode.isTrusted(URL(string: link)!), link) }
    }

    func testUnfinishedLoginTimesOut() async throws {
        let signIn = try stub("\(started)\nwhile :; do sleep 1; done")
        let start = Date()
        await assertFailure(.timedOut) { _ = try await signIn.signIn { _ in } }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.path))
        XCTAssertEqual(leftovers, [])
    }

    func testCancellingTheTaskCancelsTheLogin() async throws {
        let signIn = try stub("\(started)\nwhile :; do sleep 1; done", loginTimeout: 60)
        let shown = expectation(description: "code shown")
        let task = Task { try await signIn.signIn { _ in shown.fulfill() } }
        await fulfillment(of: [shown], timeout: 5)
        let start = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertEqual(error as? CodexSignIn.Failure, .cancelled)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertNil(CodexSignIn.Failure.cancelled.message)
    }

    func testMissingCLIAndBrokenServerFailInPlainWords() async throws {
        let missing = CodexSignIn(home: home, resolveBinary: { nil })
        XCTAssertFalse(missing.isCLIInstalled)
        await assertFailure(.missingCLI) { _ = try await missing.signIn { _ in } }
        XCTAssertNotNil(CodexSignIn.Failure.missingCLI.message)

        let broken = try stub("printf '%s\\n' 'not json'; exit 0")
        await assertFailure(.serverBroken) { _ = try await broken.signIn { _ in } }
        let insecure = try stub("""
        read -r line
        printf '%s' '{"id":2,"result":{"type":"chatgptDeviceCode","loginId":"L1",'
        printf '%s\\n' '"verificationUrl":"http://example.com","userCode":"X"}}'
        while :; do sleep 1; done
        """)
        await assertFailure(.untrustedLink) { _ = try await insecure.signIn { _ in } }
    }

    func testStateNeverStartsCodexWithoutTheFolder() async throws {
        let signIn = try stub("exit 9")
        let state = try await signIn.state()
        XCTAssertEqual(state, .signedOut)
    }

    func testStateReportsSignedInOrExpired() async throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let signedIn = try stub("""
        read -r line
        case "$line" in *account*read*) ;; *) exit 3 ;; esac
        printf '%s' '{"id":2,"result":{"account":{"type":"chatgpt","email":null,"planType":"team"},'
        printf '%s\\n' '"requiresOpenaiAuth":true}}'
        while :; do sleep 1; done
        """)
        let state = try await signedIn.state()
        XCTAssertEqual(state, .signedIn(CodexSignIn.Account(plan: "Team")))

        let expired = try stub("""
        read -r line
        printf '%s\\n' '{"id":2,"result":{"account":null,"requiresOpenaiAuth":true}}'
        while :; do sleep 1; done
        """)
        let expiredState = try await expired.state()
        XCTAssertEqual(expiredState, .expired)
    }

    func testSignOutCallsLogoutThenDeletesTheFolder() async throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let leftover = directory.appendingPathComponent(".codex-home-pending-stale", isDirectory: true)
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        let marker = directory.appendingPathComponent("logged-out")
        let signIn = try stub("""
        read -r line
        case "$line" in *account*logout*) touch "\(marker.path)" ;; *) exit 3 ;; esac
        printf '%s\\n' '{"id":2,"result":{}}'
        while :; do sleep 1; done
        """)
        try await signIn.signOut()
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.path))
        XCTAssertEqual(leftovers, [], "A replaced login left behind is swept too")
    }

    func testRemovingWithoutRevokeOrCLIStaysOffTheNetwork() async throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let marker = directory.appendingPathComponent("started")
        let local = try stub("touch \"\(marker.path)\"; exit 9")
        XCTAssertTrue(local.hasStoredLogin)
        try await local.signOut(revoke: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "Codex never started")
        XCTAssertFalse(local.hasStoredLogin)

        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let noCLI = CodexSignIn(home: home, resolveBinary: { nil })
        try await noCLI.signOut()
        XCTAssertFalse(noCLI.hasStoredLogin, "No CLI still removes the login")
    }

    func testSignOutThatCannotDeleteSaysSo() async throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        let signIn = CodexSignIn(home: home, resolveBinary: { nil })
        await assertFailure(.removeFailed) { try await signIn.signOut() }
        XCTAssertNotNil(CodexSignIn.Failure.removeFailed.message)
    }

    func testPlanNamesArePlainAndBounded() {
        XCTAssertEqual(CodexSignIn.planName("plus"), "Plus")
        XCTAssertEqual(CodexSignIn.planName("self_serve_business_prolite"), "Self Serve Business Prolite")
        XCTAssertNil(CodexSignIn.planName("unknown"))
        XCTAssertNil(CodexSignIn.planName(fakeJWT))
        XCTAssertEqual(CodexSignIn.Account(plan: nil).label, "Signed in with ChatGPT")
    }

    private func assertFailure(
        _ expected: CodexSignIn.Failure,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? CodexSignIn.Failure, expected, file: file, line: line)
        }
    }
}

// MARK: Replacing a login that already works
extension CodexSignInTests {
    func testFailedRetryKeepsTheLoginThatAlreadyWorks() async throws {
        let kept = home.appendingPathComponent("kept")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: kept)
        let signIn = try stub("""
        \(started)
        printf '%s\\n' '{"method":"account/login/completed","params":{"loginId":"L1","success":false}}'
        while :; do sleep 1; done
        """)
        await assertFailure(.rejected) { _ = try await signIn.signIn { _ in } }
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path), "A failed retry never deletes it")
        XCTAssertEqual(leftovers, [])
    }

    func testSuccessfulLoginReplacesTheOldOneWhole() async throws {
        let old = home.appendingPathComponent("old")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old)
        let signIn = try stub("""
        \(started)
        touch "$CODEX_HOME/new"
        printf '%s\\n' '{"method":"account/login/completed","params":{"loginId":"L1","success":true}}'
        \(accountRead)
        while :; do sleep 1; done
        """)
        _ = try await signIn.signIn { _ in }
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("new").path))
        XCTAssertEqual(leftovers, [])
    }

    func testCancelAfterCodexsLastReplyKeepsTheOldLogin() async throws {
        let kept = home.appendingPathComponent("kept")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: kept)
        _ = try stub("""
        \(started)
        touch "$CODEX_HOME/new"
        printf '%s\\n' '{"method":"account/login/completed","params":{"loginId":"L1","success":true}}'
        \(accountRead)
        while :; do sleep 1; done
        """)
        let box = TaskBox()
        let binary = directory.appendingPathComponent("codex")
        // Cancel arrives after Codex has said yes, in the gap before the login is installed.
        let signIn = CodexSignIn(
            home: home, resolveBinary: { binary }, loginTimeout: 1, beforeInstall: { box.cancel() }
        )
        let task = Task { try await signIn.signIn { _ in } }
        box.set(task)
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0 as? CodexSignIn.Failure, .cancelled) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path), "Cancel keeps the login that works")
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("new").path))
        XCTAssertEqual(leftovers, [])
    }
}

// MARK: Credential isolation and failures the row must explain
extension CodexSignInTests {
    func testSignOutKeepsALoginInstalledWhileLogoutWaited() async throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let signIn = try stub("""
        read -r line
        case "$line" in *account*logout*) ;; *) exit 3 ;; esac
        # A sign-in finishes while Codex is still logging out: a new folder replaces home.
        mv "$CODEX_HOME" "$CODEX_HOME-old" && mkdir "$CODEX_HOME" && touch "$CODEX_HOME/newer"
        printf '%s\\n' '{"id":2,"result":{}}'
        while :; do sleep 1; done
        """)
        try await signIn.signOut()
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("newer").path),
                      "Sign-out never deletes a login that arrived after it started")
    }

    func testStagingThatCannotBeCreatedFailsInPlainWords() async throws {
        let blocked = directory.appendingPathComponent("not-a-folder")
        try Data().write(to: blocked)
        let binary = directory.appendingPathComponent("codex")
        let signIn = CodexSignIn(home: blocked.appendingPathComponent("codex-home"), resolveBinary: { binary })
        await assertFailure(.storageFailed) { _ = try await signIn.signIn { _ in XCTFail("Shown") } }
        XCTAssertNotNil(CodexSignIn.Failure.storageFailed.message)
    }

    func testBrowserOnlyEverOpensTheFixedDevicePage() async throws {
        let signIn = try stub("""
        \(started)
        while :; do sleep 1; done
        """, loginTimeout: 0.5)
        let codes = Codes()
        await assertFailure(.timedOut) { _ = try await signIn.signIn { codes.append($0) } }
        XCTAssertEqual(codes.values.map(\.verificationURL), [CodexSignIn.DeviceCode.devicePage])
        let page = CodexSignIn.DeviceCode.devicePage.absoluteString
        let near = ["?next=https://evil.example", "/../../oauth", "#x", "/"].map { page + $0 }
        for link in near { XCTAssertFalse(CodexSignIn.DeviceCode.isTrusted(URL(string: link)!), link) }
    }

    func testCodexOnlyEverSeesTokeisOwnFolders() async throws {
        let log = directory.appendingPathComponent("homes.log")
        let signIn = try stub("""
        echo "$CODEX_HOME $(stat -f %Lp "$CODEX_HOME")" >> "\(log.path)"
        case "$line" in *initialized*) ;; *) exit 4 ;; esac
        read -r line
        case "$line" in
          *login*start*)
            printf '%s' '{"id":2,"result":{"type":"chatgptDeviceCode","loginId":"L1",'
            printf '%s\\n' '"verificationUrl":"https://auth.openai.com/codex/device","userCode":"ABCD-1234"}}'
            printf '%s\\n' '{"method":"account/login/completed","params":{"loginId":"L1","success":true}}'
            \(accountRead) ;;
          *account*logout*) printf '%s\\n' '{"id":2,"result":{}}' ;;
        esac
        while :; do sleep 1; done
        """)
        _ = try await signIn.signIn { _ in }
        try await signIn.signOut()
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].hasPrefix(directory.path + "/.codex-home-pending-"), "Sign-in runs in staging")
        XCTAssertTrue(lines[0].hasSuffix(" 700"), "Staging is private to this user")
        XCTAssertEqual(lines[1], home.path + " 700", "Logout runs in Tokei's folder, never ~/.codex")
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.path))
        XCTAssertEqual(leftovers, [])
    }
}

/// Holds the sign-in task so the install hook can cancel it.
private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<CodexSignIn.Account, Error>?
    private var wanted = false
    func set(_ task: Task<CodexSignIn.Account, Error>) {
        if lock.withLock({ self.task = task; return wanted }) { task.cancel() }
    }
    func cancel() { lock.withLock { wanted = true; return task }?.cancel() }
}

private final class Codes: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [CodexSignIn.DeviceCode] = []
    var values: [CodexSignIn.DeviceCode] { lock.withLock { stored } }
    func append(_ code: CodexSignIn.DeviceCode) { lock.withLock { stored.append(code) } }
}
