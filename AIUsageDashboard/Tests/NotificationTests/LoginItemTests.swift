import ServiceManagement
import XCTest
@testable import AIUsageDashboardCore

@MainActor
final class LoginItemTests: XCTestCase {
    func testOffWarnsWithoutRegisteringUntilClicked() {
        let service = LoginItemStub(status: .notRegistered)
        let model = LoginItemModel(service: service)
        model.refresh()
        XCTAssertFalse(model.isOn)
        XCTAssertEqual(warning(model), .loginDisabled)
        XCTAssertEqual(service.registrations, 0)
        XCTAssertEqual(service.unregistrations, 0)
        XCTAssertEqual(service.settingsOpens, 0)

        model.setEnabled(true)
        XCTAssertEqual(service.registrations, 1)
        XCTAssertTrue(model.isOn)
        XCTAssertNil(warning(model))
        XCTAssertNil(model.failure)
    }

    func testOnDoesNotWarnAndSwitchOffReadsBackStatus() {
        let service = LoginItemStub(status: .enabled)
        let model = LoginItemModel(service: service)
        XCTAssertTrue(model.isOn)
        XCTAssertNil(warning(model))
        model.setEnabled(false)
        XCTAssertEqual(service.unregistrations, 1)
        XCTAssertFalse(model.isOn)
        XCTAssertEqual(warning(model), .loginDisabled)
    }

    func testRegistrationNeedingApprovalUsesApprovalWarningAndExplicitOpen() {
        let service = LoginItemStub(status: .notRegistered)
        service.registeredStatus = .requiresApproval
        let model = LoginItemModel(service: service)
        model.setEnabled(true)
        XCTAssertTrue(model.isOn, "Startup retains its existing pending-approval switch behavior")
        XCTAssertEqual(model.status, .requiresApproval)
        XCTAssertEqual(warning(model), .loginApproval)
        XCTAssertEqual(service.settingsOpens, 0)
        model.openSettings()
        XCTAssertEqual(service.settingsOpens, 1)
        service.status = .enabled
        model.refresh()
        XCTAssertNil(warning(model), "Returning from macOS approval clears the warning")
    }

    func testRegisterFailsKeepsWarningAndReportsErrorThenCanRetry() {
        let service = LoginItemStub(status: .notRegistered)
        service.fails = true
        let model = LoginItemModel(service: service)
        model.setEnabled(true)
        XCTAssertFalse(model.isOn)
        XCTAssertEqual(warning(model), .loginDisabled)
        XCTAssertTrue(model.failure?.hasPrefix("macOS did not change it:") == true)
        XCTAssertEqual(service.registrations, 1)
        service.fails = false
        model.setEnabled(true)
        XCTAssertNil(model.failure)
        XCTAssertNil(warning(model))
    }

    func testBriefingOrAlertsOffSuppressesLoginWarnings() {
        for status in [SMAppService.Status.notRegistered, .requiresApproval] {
            let service = LoginItemStub(status: status)
            let model = LoginItemModel(service: service)
            XCTAssertNil(model.briefingWarning(
                briefingEnabled: false, alertsEnabled: true, notificationsDenied: false
            ))
            XCTAssertNil(model.briefingWarning(
                briefingEnabled: true, alertsEnabled: false, notificationsDenied: false
            ))
            XCTAssertEqual(service.registrations, 0)
        }
    }

    func testBlockedNotificationsTakePrecedenceOverBothLoginWarnings() {
        for status in [SMAppService.Status.notRegistered, .requiresApproval, .enabled] {
            let service = LoginItemStub(status: status)
            let model = LoginItemModel(service: service)
            XCTAssertEqual(model.briefingWarning(
                briefingEnabled: true, alertsEnabled: true, notificationsDenied: true
            ), .notificationsBlocked)
            XCTAssertEqual(service.registrations, 0)
        }
    }

    func testRefreshReflectsExternalChangesWithoutMutatingService() {
        let service = LoginItemStub(status: .enabled)
        let model = LoginItemModel(service: service)
        service.status = .notRegistered
        model.refresh()
        XCTAssertEqual(warning(model), .loginDisabled)
        service.status = .requiresApproval
        model.refresh()
        XCTAssertEqual(warning(model), .loginApproval)
        XCTAssertEqual(service.registrations, 0)
        XCTAssertEqual(service.unregistrations, 0)
    }

    #if DEBUG
    func testDemoUsesInMemoryLoginItemForEveryProofState() throws {
        let suite = "LoginItemTests.\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        store.set("demo", forKey: "TokeiProofFixture")
        for value in ["off", "on", "approval", "failure"] {
            store.set(value, forKey: "TokeiProofLoginItem")
            let model = LoginItemModel.live(store: store)
            switch value {
            case "on": XCTAssertNil(warning(model))
            case "approval": XCTAssertEqual(warning(model), .loginApproval)
            default: XCTAssertEqual(warning(model), .loginDisabled)
            }
            model.openSettings() // Never opens a real macOS approval surface.
            model.setEnabled(true)
            if value == "failure" {
                XCTAssertNotNil(model.failure)
                XCTAssertFalse(model.isOn)
            } else {
                XCTAssertNil(warning(model))
                model.setEnabled(false)
                XCTAssertEqual(warning(model), .loginDisabled)
            }
        }
    }
    #endif

    private func warning(_ model: LoginItemModel) -> LoginItemModel.BriefingWarning? {
        model.briefingWarning(briefingEnabled: true, alertsEnabled: true, notificationsDenied: false)
    }
}

@MainActor
private final class LoginItemStub: LoginItemServicing {
    var status: SMAppService.Status
    var registeredStatus = SMAppService.Status.enabled
    var fails = false
    var registrations = 0
    var unregistrations = 0
    var settingsOpens = 0

    init(status: SMAppService.Status) { self.status = status }

    func register() throws {
        registrations += 1
        if fails { throw CocoaError(.featureUnsupported) }
        status = registeredStatus
    }

    func unregister() throws {
        unregistrations += 1
        status = .notRegistered
    }

    func openSettings() { settingsOpens += 1 }
}

@MainActor
final class PopoverLoginOfferTests: XCTestCase {
    private var store: UserDefaults!
    private var suite: String!
    private var service: LoginItemStub!
    private var model: LoginItemModel!

    override func setUp() {
        super.setUp()
        suite = "PopoverLoginOfferTests.\(UUID().uuidString)"
        store = UserDefaults(suiteName: suite)
        service = LoginItemStub(status: .notRegistered)
        model = LoginItemModel(service: service, store: store)
    }

    override func tearDown() {
        store.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testShownForPaidReadingWithoutChangingLoginItem() {
        XCTAssertTrue(shown())
        XCTAssertFalse(model.popoverAnswered)
        XCTAssertEqual(service.registrations, 0)
        XCTAssertEqual(service.unregistrations, 0)
    }

    func testBriefingOffAlertsOffAndDeniedNotificationsSuppressOffer() {
        XCTAssertFalse(shown(briefing: false))
        XCTAssertFalse(shown(alerts: false))
        XCTAssertFalse(shown(denied: true))
        XCTAssertEqual(service.registrations, 0)
    }

    func testAlreadyOnAndNeedsApprovalDoNotOfferRegistration() {
        for status in [SMAppService.Status.enabled, .requiresApproval] {
            service.status = status
            model.refresh()
            XCTAssertFalse(shown())
        }
        XCTAssertEqual(service.registrations, 0)
    }

    func testNoReadingsAndNonPlanCreditsDoNotOffer() {
        XCTAssertFalse(shown(snapshots: []))
        XCTAssertFalse(shown(snapshots: [snapshot(windows: [])]))
        XCTAssertFalse(shown(snapshots: [snapshot(windows: [window(used: nil)])]))
        XCTAssertFalse(shown(snapshots: [snapshot(windows: [window(type: .credits)])]))
    }

    func testWasteLineWaitsWithoutRememberingAnAnswer() {
        XCTAssertFalse(shown(waste: true))
        XCTAssertFalse(store.bool(forKey: LoginItemModel.popoverAnsweredKey))
        XCTAssertTrue(shown(waste: false))
    }

    func testEitherAnswerIsRememberedAcrossModelsAndLaterSettingsChanges() {
        for enable in [false, true] {
            store.removeObject(forKey: LoginItemModel.popoverAnsweredKey)
            service.status = .notRegistered
            model = LoginItemModel(service: service, store: store)
            let registrations = service.registrations
            model.answerPopoverOffer(enable: enable)
            XCTAssertEqual(service.registrations, registrations + (enable ? 1 : 0))
            XCTAssertFalse(shown())
            XCTAssertTrue(store.bool(forKey: LoginItemModel.popoverAnsweredKey))
            model.setEnabled(false) // A later explicit Settings change must not ask again.
            model = LoginItemModel(service: service, store: store)
            XCTAssertFalse(shown())
        }
    }

    func testRegistrationFailureRemembersAnswerAndUsesSettingsError() {
        service.fails = true
        model.answerPopoverOffer(enable: true)
        XCTAssertEqual(service.registrations, 1)
        XCTAssertFalse(shown())
        XCTAssertTrue(model.failure?.hasPrefix("macOS did not change it:") == true)
        XCTAssertFalse(model.isOn)
        model = LoginItemModel(service: service, store: store)
        XCTAssertFalse(shown())
    }

    func testRegistrationApprovalRemembersAnswerWithoutOpeningSettings() {
        service.registeredStatus = .requiresApproval
        model.answerPopoverOffer(enable: true)
        XCTAssertEqual(model.status, .requiresApproval)
        XCTAssertFalse(shown())
        XCTAssertEqual(service.settingsOpens, 0)
    }

    #if DEBUG
    func testDemoAnswerDoesNotPersistAndDemoRecreationKeepsSessionAnswer() {
        // Foundation's argument domain is process-wide, even with a named suite.
        let arguments = store.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        store.set("demo", forKey: "TokeiProofFixture")
        store.set("off", forKey: "TokeiProofLoginItem")
        model = LoginItemModel.live(store: store)
        model.answerPopoverOffer(enable: true)
        XCTAssertTrue(model.isOn)
        XCTAssertNil(store.persistentDomain(forName: suite)?[LoginItemModel.popoverAnsweredKey])
        model = LoginItemModel.live(store: store)
        XCTAssertFalse(shown())
    }
    #endif

    private func shown(snapshots: [ProviderSnapshot]? = nil, briefing: Bool = true,
                       alerts: Bool = true, denied: Bool = false, waste: Bool = false) -> Bool {
        model.showsPopoverOffer(snapshots: snapshots ?? [snapshot(windows: [window()])],
            briefingEnabled: briefing, alertsEnabled: alerts, notificationsDenied: denied, wasteLinePresent: waste)
    }

    private func snapshot(windows: [QuotaWindow]) -> ProviderSnapshot {
        ProviderSnapshot(providerID: .codex, displayName: "Codex", authStatus: .authenticated,
                         quotaWindows: windows, todayUsage: .unavailable, weekUsage: .unavailable)
    }

    private func window(type: QuotaWindowType = .weekly, used: Double? = 20) -> QuotaWindow {
        QuotaWindow(providerID: .codex, type: type, used: used, limit: 100,
                    confidence: .providerReported, source: "test")
    }
}
