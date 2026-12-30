import AppKit
import XCTest
import UserNotifications
@testable import AIUsageDashboardCore

final class NotificationResponseTests: XCTestCase {
    func testMorningAndBurnResponsesOpenOverview() {
        XCTAssertEqual(NotificationDestination.destination(for: "morning_demo-window"), .overview)
        XCTAssertEqual(NotificationDestination.destination(for: "burn_demo-window"), .overview)
    }

    func testUnknownResponseDoesNotNavigate() {
        XCTAssertNil(NotificationDestination.destination(for: "unknown_demo-window"))
        XCTAssertNil(NotificationDestination.destination(for: ""))
    }
    @MainActor
    func testCopyActionForWindowAndMorningCopiesExactCommandAndConfirms() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        for identifier in ["burn_window|demo-codex", "morning_demo-window"] {
            let result = MorningCommand.response(action: MorningCommand.action, identifier: identifier,
                                                command: "codex", pasteboard: pasteboard)
            XCTAssertEqual(pasteboard.string(forType: .string), "codex")
            XCTAssertEqual(result?.body, "Copied")
            XCTAssertEqual(result?.identifier, "route_command_copied")
            XCTAssertEqual(result?.sound, false)
        }
    }

    @MainActor
    func testInvalidCopyResponsesLeavePasteboardAndDoNotConfirm() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("keep", forType: .string)
        for identifier in ["burn_badge|streak7", "burn_record|bestDay", "unknown", ""] {
            XCTAssertNil(MorningCommand.response(action: MorningCommand.action, identifier: identifier,
                                                 command: "codex", pasteboard: pasteboard))
        }
        for command in [nil, ""] as [String?] {
            XCTAssertNil(MorningCommand.response(action: MorningCommand.action, identifier: "burn_window|demo",
                                                 command: command, pasteboard: pasteboard))
        }
        XCTAssertNil(MorningCommand.response(action: UNNotificationDefaultActionIdentifier,
                                             identifier: "burn_window|demo", command: "codex", pasteboard: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "keep")
    }

}
