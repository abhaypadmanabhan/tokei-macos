import Combine
import Sparkle
import XCTest

@MainActor
final class AutomaticUpdateTests: XCTestCase {
    func testShowsInjectedValueWithoutWritingIt() {
        for value in [false, true] {
            let updater = UpdaterStub(enabled: value)
            let settings = AutomaticUpdateSettings(updater: updater)
            XCTAssertTrue(settings.isVisible)
            XCTAssertEqual(settings.isOn, value)
            XCTAssertEqual(updater.writes, 0, "Opening Settings must preserve the user's choice")
        }
    }

    func testSwitchWritesBothValuesToUpdater() {
        let updater = UpdaterStub(enabled: false)
        let settings = AutomaticUpdateSettings(updater: updater)
        settings.isOn = true
        XCTAssertTrue(updater.automaticallyDownloadsUpdates)
        XCTAssertTrue(settings.isOn)
        settings.isOn = false
        XCTAssertFalse(updater.automaticallyDownloadsUpdates)
        XCTAssertFalse(settings.isOn)
        XCTAssertEqual(updater.writes, 2)
    }

    func testDisallowedUpdatesHideTheSwitchAndIgnoreWrites() {
        let updater = UpdaterStub(enabled: false)
        updater.allowsAutomaticUpdates = false
        let settings = AutomaticUpdateSettings(updater: updater)
        XCTAssertFalse(settings.isVisible)
        settings.isOn = true
        XCTAssertEqual(updater.writes, 0)
        XCTAssertFalse(updater.automaticallyDownloadsUpdates)
    }

    func testExternalChangesInvalidateAndAreReadWithoutACachedCopy() {
        let updater = UpdaterStub(enabled: false)
        let settings = AutomaticUpdateSettings(updater: updater)
        var redraws = 0
        let observation = settings.objectWillChange.sink { redraws += 1 }
        updater.automaticallyDownloadsUpdates = true
        XCTAssertTrue(settings.isOn)
        updater.allowsAutomaticUpdates = false
        XCTAssertFalse(settings.isVisible)
        XCTAssertEqual(redraws, 2)
        withExtendedLifetime(observation) {}
    }

    func testFreshSparkleHostDefaultsOffAndPersistsOnlyAnExplicitChoice() throws {
        let (updater, bundle, folder) = try freshUpdater()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: bundle.bundleIdentifier!)
            try? FileManager.default.removeItem(at: folder)
        }
        XCTAssertTrue(updater.allowsAutomaticUpdates)
        let settings = AutomaticUpdateSettings(updater: updater)
        XCTAssertFalse(settings.isOn)
        XCTAssertNil(UserDefaults.standard.persistentDomain(forName: bundle.bundleIdentifier!))
        settings.isOn = true
        XCTAssertTrue(updater.automaticallyDownloadsUpdates)
        let reopened = SPUUpdater(hostBundle: bundle, applicationBundle: bundle,
            userDriver: SPUStandardUserDriver(hostBundle: bundle, delegate: nil), delegate: nil)
        XCTAssertTrue(AutomaticUpdateSettings(updater: reopened).isOn)
        settings.isOn = false
        XCTAssertFalse(updater.automaticallyDownloadsUpdates)
    }

    func testSparkleKVOInvalidatesSettingsForExternalPreferenceChanges() async throws {
        let (updater, bundle, folder) = try freshUpdater()
        defer {
            UserDefaults.standard.removePersistentDomain(forName: bundle.bundleIdentifier!)
            try? FileManager.default.removeItem(at: folder)
        }
        let settings = AutomaticUpdateSettings(updater: updater)
        let redraw = expectation(description: "Sparkle preference change redraws Settings")
        let observation = settings.objectWillChange.sink { redraw.fulfill() }
        updater.automaticallyDownloadsUpdates = true
        await fulfillment(of: [redraw], timeout: 2)
        XCTAssertTrue(settings.isOn)
        withExtendedLifetime(observation) {}
    }

    private func freshUpdater() throws -> (SPUUpdater, Bundle, URL) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutomaticUpdateTests-\(UUID().uuidString).bundle")
        let contents = folder.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": "test.tokei.automatic-updates.\(UUID().uuidString)",
            "CFBundleVersion": "1", "CFBundlePackageType": "BNDL",
            "SUEnableAutomaticChecks": true, "SUAutomaticallyUpdate": false
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let bundle = try XCTUnwrap(Bundle(url: folder))
        // Never start this updater: no feed access, prompts, or installed-app changes.
        let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle,
            userDriver: SPUStandardUserDriver(hostBundle: bundle, delegate: nil), delegate: nil)
        return (updater, bundle, folder)
    }
}

@MainActor
private final class UpdaterStub: AutomaticUpdateProviding {
    private let changes = PassthroughSubject<Void, Never>()
    private(set) var writes = 0
    var automaticallyDownloadsUpdates: Bool {
        didSet { writes += 1; changes.send() }
    }
    var allowsAutomaticUpdates = true { didSet { changes.send() } }
    var automaticUpdateChanges: AnyPublisher<Void, Never> { changes.eraseToAnyPublisher() }

    init(enabled: Bool) { automaticallyDownloadsUpdates = enabled }
}
