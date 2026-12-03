import XCTest
@testable import AIUsageDashboardCore

/// Drives the installed Codex CLI in a throwaway CODEX_HOME. Skipped unless a manual run sets
/// `TOKEI_LIVE_CODEX=1` (`TEST_RUNNER_TOKEI_LIVE_CODEX=1 xcodebuild test ...`): it asks
/// ChatGPT for a real device code, then cancels it. It never completes a login.
final class CodexSignInLiveTests: XCTestCase {
    private var directory: URL!
    private var home: URL { directory.appendingPathComponent("codex-home", isDirectory: true) }

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TOKEI_LIVE_CODEX"] == "1",
                          "Set TOKEI_LIVE_CODEX=1 to drive the installed Codex CLI")
        try XCTSkipIf(CodexRateLimitClient.resolveBinary() == nil, "No Codex CLI installed")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testInstalledCLIStartsAChatGPTDeviceLoginThatCancelsCleanly() async throws {
        let signIn = CodexSignIn(home: home)
        let shown = expectation(description: "device code")
        let codes = LiveCodes()
        let task = Task { try await signIn.signIn { codes.set($0); shown.fulfill() } }
        await fulfillment(of: [shown], timeout: 30)
        let code = try XCTUnwrap(codes.value)
        XCTAssertTrue(CodexSignIn.DeviceCode.isTrusted(code.verificationURL), code.verificationURL.absoluteString)
        XCTAssertFalse(code.userCode.isEmpty)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertEqual(error as? CodexSignIn.Failure, .cancelled)
        }
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(left, [], "A cancelled login leaves nothing behind")
    }

    func testInstalledCLIReportsNoAccountThenLogsOutAndDeletes() async throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let signIn = CodexSignIn(home: home)
        let state = try await signIn.state()
        XCTAssertEqual(state, .expired, "A folder without a login reads as expired")
        try await signIn.signOut()
        XCTAssertFalse(signIn.hasStoredLogin)
    }
}

private final class LiveCodes: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: CodexSignIn.DeviceCode?
    var value: CodexSignIn.DeviceCode? { lock.withLock { stored } }
    func set(_ code: CodexSignIn.DeviceCode) { lock.withLock { stored = code } }
}
