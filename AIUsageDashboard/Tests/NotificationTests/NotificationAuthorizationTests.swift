import XCTest
import UserNotifications
@testable import AIUsageDashboardCore

@MainActor
final class NotificationAuthorizationTests: XCTestCase {
    func testNotAskedShowsNothing() async {
        let model = NotificationAuthorizationModel(center: AuthorizationReader(status: .notDetermined))
        await model.refresh()
        XCTAssertFalse(model.isDenied)
    }

    func testDeniedShowsWarning() async {
        let model = NotificationAuthorizationModel(center: AuthorizationReader(status: .denied))
        await model.refresh()
        XCTAssertTrue(model.isDenied)
    }

    func testAllowedShowsNothing() async {
        for status in [UNAuthorizationStatus.authorized, .provisional, .ephemeral] {
            let model = NotificationAuthorizationModel(center: AuthorizationReader(status: status))
            await model.refresh()
            XCTAssertFalse(model.isDenied)
        }
    }

    func testDeniedThenAllowedOnReturnClearsWarning() async {
        let center = AuthorizationReader(status: .denied)
        let model = NotificationAuthorizationModel(center: center)
        await model.refresh()
        XCTAssertTrue(model.isDenied)
        await center.setStatus(.authorized)
        await model.refresh()
        XCTAssertFalse(model.isDenied)
        // The reader protocol exposes no authorization request or preference writes.
        let reads = await center.reads
        XCTAssertEqual(reads, 2)
    }

    func testSettingsDestinationIsNotificationsPane() {
        XCTAssertEqual(NotificationAuthorizationModel.settingsURL.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.notifications")
    }
}

private actor AuthorizationReader: NotificationAuthorizationReading {
    private var status: UNAuthorizationStatus
    private(set) var reads = 0

    init(status: UNAuthorizationStatus) { self.status = status }
    func setStatus(_ status: UNAuthorizationStatus) { self.status = status }
    func authorizationStatus() async -> UNAuthorizationStatus {
        reads += 1
        return status
    }
}
