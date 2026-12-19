import XCTest
@testable import AIUsageDashboardCore

final class GrokLoginRefresherTests: XCTestCase {
    private var home: URL!
    private var binary: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let directory = home.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        binary = directory.appendingPathComponent("grok")
        try installFixture("#!/bin/sh\nexit 0\n")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    func testResolverAcceptsTrustedExecutableAndResolvesSymlink() throws {
        let link = home.appendingPathComponent("grok-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: binary)
        XCTAssertEqual(CLIGrokLoginRefresher.resolveBinary(candidates: [link]), binary.resolvingSymlinksInPath())
    }

    func testResolverRejectsWritableFileOrParentAndNonExecutable() throws {
        for mode in [0o722, 0o770, 0o600] {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: binary.path)
            XCTAssertNil(CLIGrokLoginRefresher.resolveBinary(candidates: [binary]))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o777],
                                             ofItemAtPath: binary.deletingLastPathComponent().path)
        XCTAssertNil(CLIGrokLoginRefresher.resolveBinary(candidates: [binary]))
    }

    func testResolverRejectsDirectoryAndMissingFile() {
        XCTAssertNil(CLIGrokLoginRefresher.resolveBinary(candidates: [home, home.appendingPathComponent("missing")]))
    }

    func testRunnerUsesModelsNullStdinHomeAndMinimalEnvironment() async throws {
        // Executed only from this temporary fixture; never resolve the installed Grok.
        try installFixture("""
        #!/bin/sh
        [ "$#" -eq 1 ] && [ "$1" = models ] || exit 10
        [ "$(pwd -P)" = "$(cd "$HOME" && pwd -P)" ] || exit 11
        [ "$PATH" = /usr/bin:/bin:/usr/sbin:/sbin ] || exit 12
        [ "$GROK_HOME" = "$HOME/fixture-grok" ] || exit 13
        [ -z "${TOKEI_TEST_SECRET+x}" ] || exit 14
        if read -r ignored; then exit 15; fi
        echo fixture-output-discarded
        echo fixture-error-discarded >&2
        exit 0
        """)
        let refresher = CLIGrokLoginRefresher(
            home: home,
            environment: ["GROK_HOME": home.appendingPathComponent("fixture-grok").path,
                          "TOKEI_TEST_SECRET": "fixture-only", "PATH": "/untrusted"],
            candidates: [binary]
        )
        let result = await refresher.refresh()
        XCTAssertTrue(result)
    }

    func testRunnerReportsNonzeroExitAsFailure() async throws {
        try installFixture("#!/bin/sh\nexit 1\n")
        let refresher = CLIGrokLoginRefresher(home: home, environment: [:], candidates: [binary])
        let result = await refresher.refresh()
        XCTAssertFalse(result)
    }

    func testCLIInstalledAfterInitIsFound() async throws {
        try FileManager.default.removeItem(at: binary)
        let refresher = CLIGrokLoginRefresher(home: home, environment: [:], candidates: [binary])
        XCTAssertFalse(refresher.isAvailable)
        try installFixture("#!/bin/sh\nexit 0\n")
        XCTAssertTrue(refresher.isAvailable)
        let result = await refresher.refresh()
        XCTAssertTrue(result)
    }

    func testCLIUpgradeAfterInitRunsNewSymlinkTarget() async throws {
        try installFixture("#!/bin/sh\nexit 1\n")
        let link = home.appendingPathComponent("grok-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: binary)
        let refresher = CLIGrokLoginRefresher(home: home, environment: [:], candidates: [link])
        XCTAssertTrue(refresher.isAvailable)

        let upgraded = binary.deletingLastPathComponent().appendingPathComponent("grok-upgraded")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: upgraded)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: upgraded.path)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: upgraded)
        let result = await refresher.refresh()
        XCTAssertTrue(result)
    }

    func testRunnerRechecksTrustBeforeLaunch() async throws {
        let refresher = CLIGrokLoginRefresher(home: home, environment: [:], candidates: [binary])
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: binary.path)
        let result = await refresher.refresh()
        XCTAssertFalse(result)
    }

    private func installFixture(_ script: String) throws {
        try Data((script + "\n").utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
    }
}
