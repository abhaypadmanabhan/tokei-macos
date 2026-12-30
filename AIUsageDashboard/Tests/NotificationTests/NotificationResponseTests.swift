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
    func testAccountCommandsAreAllowedLiterally() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        for command in ["tokei start --for codex", "tokei start --for claude_code"] {
            XCTAssertTrue(MorningCommand.copy(action: MorningCommand.action, command: command, pasteboard: pasteboard))
            XCTAssertEqual(pasteboard.string(forType: .string), command)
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
        for command in [nil, "", "codex; echo tampered", "tokei start --for codex -- evil",
                        "tokei start --for unknown", "tokei start --for claude_code\n"] as [String?] {
            XCTAssertNil(MorningCommand.response(action: MorningCommand.action, identifier: "burn_window|demo",
                                                 command: command, pasteboard: pasteboard))
        }
        XCTAssertNil(MorningCommand.response(action: UNNotificationDefaultActionIdentifier,
                                             identifier: "burn_window|demo", command: "codex", pasteboard: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "keep")
    }

}
