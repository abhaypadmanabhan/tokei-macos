import Foundation
import XCTest
@testable import AIUsageDashboardCore

final class RouteTerminalLaunchTests: XCTestCase {
    private var root: URL!
    private var helper: URL { root.appendingPathComponent("helper ' $ ` \n/tokei") }
    private var bin: URL { root.appendingPathComponent("bin") }
    private var commands: URL { root.appendingPathComponent("Tokei/LaunchCommands") }
    private var launch: RouteTerminalLaunch {
        RouteTerminalLaunch(provider: "codex", helper: helper, searchPath: bin.path)
    }

    override func setUpWithError() throws {
        root = try CLITestSupport.temporaryDirectory()
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try executable(helper, script: """
        #!/bin/sh
        [ "$1" = start ] && [ "$2" = --for ] && [ "$3" = codex ] || exit 64
        exec codex

        """)
        try executable(bin.appendingPathComponent("codex"), script: "#!/bin/sh\n/bin/pwd -P\nexit 37\n")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func executable(_ url: URL, script: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    func testHostileFolderNamesExecuteLiterallyAndDeleteTheCommandBeforeTheAgent() throws {
        try executable(bin.appendingPathComponent("codex"), script: """
        #!/bin/sh
        [ ! -e "$COMMAND_FILE" ] || exit 98
        /bin/pwd -P
        exit 37

        """)
        for name in ["spaces here", "single' double\"", "$dollar $(touch INJECTED)",
                     "`touch INJECTED`", "first\nsecond", "-leading-dash"] {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = try launch.prepare(in: commands, folder: folder)
            let output = try execute(file)
            XCTAssertEqual(output.0, 37, output.1)
            // /var and /private/var alias on macOS; compare the actual directory identity.
            let reported = URL(fileURLWithPath: String(output.1.dropLast()))
            XCTAssertEqual(reported.lastPathComponent, name)
            let actual = try FileManager.default.attributesOfItem(atPath: reported.path)
            let expected = try FileManager.default.attributesOfItem(atPath: folder.path)
            XCTAssertEqual(actual[.systemFileNumber] as? NSNumber, expected[.systemFileNumber] as? NSNumber)
            XCTAssertEqual(actual[.systemNumber] as? NSNumber, expected[.systemNumber] as? NSNumber)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("INJECTED").path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("INJECTED").path))
        }
    }

    func testFileAndDirectoryAreOwnerOnlyEvenWhenDirectoryAlreadyExists() throws {
        try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o755])
        let first = try launch.prepare(in: commands, folder: root)
        let second = try launch.prepare(in: commands, folder: root)
        XCTAssertNotEqual(first, second)
        for url in [commands, first, second] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        }
        XCTAssertEqual(first.pathExtension, "command")
    }

    func testMissingUnreadableAndRemovedFoldersCannotLaunch() throws {
        let folder = root.appendingPathComponent("project")
        XCTAssertFalse(RouteTerminalLaunch.usableFolder(folder))
        XCTAssertThrowsError(try launch.prepare(in: commands, folder: folder))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        XCTAssertFalse(RouteTerminalLaunch.usableFolder(folder))
        XCTAssertThrowsError(try launch.prepare(in: commands, folder: folder))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let file = try launch.prepare(in: commands, folder: folder)
        try FileManager.default.removeItem(at: folder)
        XCTAssertNotEqual(try execute(file).0, 37, "Folder removed after the picker must never run the agent elsewhere")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(RouteTerminalLaunch.usableFolder(helper))
    }

    func testRememberedFolderIsReusedAndMissingOrUnreadableMeansChooseAgain() throws {
        let suite = "RouteTerminalLaunchTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(RouteTerminalLaunch.rememberedFolder(in: defaults))
        let folder = root.appendingPathComponent("remembered")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults.set(folder.path, forKey: "routeProjectFolder")
        XCTAssertEqual(RouteTerminalLaunch.rememberedFolder(in: defaults)?.path, folder.path)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        XCTAssertNil(RouteTerminalLaunch.rememberedFolder(in: defaults))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try FileManager.default.removeItem(at: folder)
        XCTAssertNil(RouteTerminalLaunch.rememberedFolder(in: defaults))
    }

    func testMissingAgentHelperAndUnsupportedProviderHideStart() throws {
        XCTAssertTrue(launch.isAvailable)
        let unsupported = RouteTerminalLaunch(provider: "copilot", helper: helper, searchPath: bin.path)
        XCTAssertFalse(unsupported.isAvailable)
        XCTAssertThrowsError(try unsupported.prepare(in: commands, folder: root))
        try FileManager.default.removeItem(at: bin.appendingPathComponent("codex"))
        XCTAssertFalse(launch.isAvailable)
        XCTAssertThrowsError(try launch.prepare(in: commands, folder: root))
        try executable(bin.appendingPathComponent("codex"), script: "#!/bin/sh\nexit 0\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: helper.path)
        XCTAssertFalse(launch.isAvailable)
        try FileManager.default.removeItem(at: helper)
        XCTAssertFalse(launch.isAvailable)
    }

    func testLaunchDirectoryCannotBeASymlink() throws {
        let target = root.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: commands.deletingLastPathComponent(),
                                               withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: commands, withDestinationURL: target)
        XCTAssertThrowsError(try launch.prepare(in: commands, folder: root))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
    }

    func testDemoSnapshotIsPassedLiterallyAndRealHelperStartsOnlyTheFakeAgent() throws {
        let actualHelper = Bundle(for: FrameCapture.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("tokei")
        let now = Date()
        let row = AgentRouteRow(id: "codex", provider: "codex", providerName: "Codex", accountLabel: nil,
            windowType: "weekly", windowLabel: nil, remainingPercent: 70,
            resetAt: now.addingTimeInterval(300), secondsToReset: nil, paceState: nil,
            disposition: "ready", reason: "fictional", validUntil: now.addingTimeInterval(300), expiringAt: nil)
        let value = AgentSnapshot(generatedAt: now, providers: [], aggregateUtilizationPercent: nil,
            recommendation: nil, route: AgentRoute(generatedAt: now, rows: [row], unknown: []))
        let snapshot = root.appendingPathComponent("demo snapshot ' $ `\n.json")
        try AgentSnapshot.makeEncoder().encode(value).write(to: snapshot)
        let actual = RouteTerminalLaunch(provider: "codex", helper: actualHelper, searchPath: bin.path)
        let file = try actual.prepare(in: commands, folder: root, snapshot: snapshot)
        let output = try execute(file)
        XCTAssertEqual(output.0, 37, output.1)
        XCTAssertTrue(output.1.contains("Starting Codex:"), output.1)
        XCTAssertTrue(output.1.hasSuffix(root.lastPathComponent + "\n"), output.1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    private func execute(_ file: URL) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = file
        process.currentDirectoryURL = root
        process.environment = ["COMMAND_FILE": file.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, try XCTUnwrap(String(bytes: data, encoding: .utf8)))
    }
}

final class RouteTerminalChoiceTests: XCTestCase {
    func testSavedChoiceIsUsedAndRoundTripsAcrossDefaultsInstances() throws {
        let suite = "RouteTerminalChoiceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("dev.warp.Warp-Stable", forKey: "routeTerminalBundleID")
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        let saved = try XCTUnwrap(reopened.string(forKey: "routeTerminalBundleID"))
        XCTAssertEqual(RouteTerminalChoice.selected(savedBundleID: saved, installed: [.terminal, .warp]), .warp)
    }

    func testUninstalledSavedChoiceFallsBackToTerminal() {
        XCTAssertEqual(RouteTerminalChoice.selected(savedBundleID: "dev.warp.Warp-Stable",
                                                   installed: [.terminal]), .terminal)
    }

    func testUnknownBundleIDCannotLaunchEvenWhenInstalled() {
        let installed = RouteTerminalChoice.installed { _ in true }
        XCTAssertEqual(RouteTerminalChoice.selected(savedBundleID: "example.untrusted",
                                                   installed: installed), .terminal)
    }

    func testOnlyTerminalInstalledDoesNotOfferPicker() {
        let installed = RouteTerminalChoice.installed { $0 == "com.apple.Terminal" }
        XCTAssertEqual(installed, [.terminal])
        XCTAssertFalse(installed.count > 1)
    }

    func testCandidatesAreFilteredByInstallation() {
        XCTAssertEqual(RouteTerminalChoice.installed { $0 == "dev.warp.Warp-Stable" }, [.warp])
        XCTAssertTrue(RouteTerminalChoice.installed { _ in false }.isEmpty)
    }
}
