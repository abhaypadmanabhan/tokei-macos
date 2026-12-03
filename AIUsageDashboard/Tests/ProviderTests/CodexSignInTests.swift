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
        try? FileManager.default.removeItem(at: directory)
    }

    private func stub(_ body: String, loginTimeout: TimeInterval = 1) throws -> CodexSignIn {
        let binary = directory.appendingPathComponent("codex")
        // JSONSerialization escapes "/" and does not fix key order, so each pattern checks one fact.
        let script = """
        #!/bin/sh
        [ "$1" = "app-server" ] || exit 7
        [ "$CODEX_HOME" = "\(home.path)" ] || exit 8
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
        XCTAssertEqual(codes.values, [CodexSignIn.DeviceCode(
            verificationURL: URL(string: "https://auth.openai.com/codex/device")!, userCode: "ABCD-1234"
        )])
        let mode = try FileManager.default.attributesOfItem(atPath: home.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700)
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
    }

    func testUnfinishedLoginTimesOut() async throws {
        let signIn = try stub("\(started)\nwhile :; do sleep 1; done")
        let start = Date()
        await assertFailure(.timedOut) { _ = try await signIn.signIn { _ in } }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.path))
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
        await assertFailure(.serverBroken) { _ = try await insecure.signIn { _ in } }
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
        let marker = directory.appendingPathComponent("logged-out")
        let signIn = try stub("""
        read -r line
        case "$line" in *account*logout*) touch "\(marker.path)" ;; *) exit 3 ;; esac
        printf '%s\\n' '{"id":2,"result":{}}'
        while :; do sleep 1; done
        """)
        await signIn.signOut()
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.path))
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

private final class Codes: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [CodexSignIn.DeviceCode] = []
    var values: [CodexSignIn.DeviceCode] { lock.withLock { stored } }
    func append(_ code: CodexSignIn.DeviceCode) { lock.withLock { stored.append(code) } }
}
