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
