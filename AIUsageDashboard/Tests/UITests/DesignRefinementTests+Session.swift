import CoreGraphics
import XCTest

extension DesignRefinementTests {
    func testFocusRingSessionRequirementRejectsBackgroundAndAllowsAqua() throws {
        // SSH can reach the window server, so a non-nil CGSession dictionary
        // does not imply that the focus-rendering assertions can run (#180).
        XCTAssertThrowsError(try requireFocusRingAquaSession(managerName: "Background\n", session: [:])) { error in
            XCTAssertTrue(error is XCTSkip, "Background must skip the GUI-only pixel test")
        }
        try requireFocusRingAquaSession(managerName: "Aqua\n", session: [:])
    }

    func testFocusRingSessionRequirementSkipsLockedAqua() {
        XCTAssertThrowsError(try requireFocusRingAquaSession(
            managerName: "Aqua", session: ["CGSSessionScreenIsLocked": true]
        )) { error in
            XCTAssertTrue(error is XCTSkip)
            XCTAssertTrue(String(describing: error).contains("screen is locked; focus pixels not checked"))
        }
    }

    func testFocusRingSessionRequirementAllowsUnlockedAqua() throws {
        try requireFocusRingAquaSession(managerName: "Aqua", session: ["CGSSessionScreenIsLocked": false])
    }

    func testFocusRingSessionRequirementAllowsMissingLockState() throws {
        try requireFocusRingAquaSession(managerName: "Aqua", session: [:])
        try requireFocusRingAquaSession(managerName: "Aqua", session: nil)
    }

    func requireFocusRingAquaSession(
        managerName: String,
        session: [String: Any]? = CGSessionCopyCurrentDictionary() as? [String: Any]
    ) throws {
        guard managerName.trimmingCharacters(in: .whitespacesAndNewlines) == "Aqua" else {
            throw XCTSkip("needs an Aqua launchd session for focus rendering (#180)")
        }
        if session?["CGSSessionScreenIsLocked"] as? Bool == true {
            throw XCTSkip("screen is locked; focus pixels not checked")
        }
    }
}
