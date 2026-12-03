import XCTest
@testable import AIUsageDashboardCore

/// WP-C AC 4: the status strip's 1 Hz clock runs only while the dashboard is on screen.
@MainActor
final class SecondTickerTests: XCTestCase {
    func testAHiddenDashboardHasNoTimerAndNothingFires() {
        let ticker = SecondTicker(schedule: { _ in XCTFail("a hidden dashboard must not schedule a timer") })
        ticker.setVisible(false)
        XCTAssertFalse(ticker.isRunning)
        XCTAssertEqual(ticker.fires, 0)
    }

    func testItTicksWhileVisibleAndStopsTheMomentItHides() throws {
        var scheduledTimer: Timer?
        var clock = Date(timeIntervalSince1970: 1_000)
        let ticker = SecondTicker(clock: { clock }, schedule: { scheduledTimer = $0 })
        ticker.setVisible(true)
        let timer = try XCTUnwrap(scheduledTimer)
        XCTAssertEqual(timer.timeInterval, 1)
        XCTAssertTrue(ticker.isRunning)
        clock = Date(timeIntervalSince1970: 1_001)
        timer.fire()
        XCTAssertEqual(ticker.fires, 1)
        XCTAssertEqual(ticker.now, clock)

        ticker.setVisible(false)
        XCTAssertFalse(ticker.isRunning)
        XCTAssertFalse(timer.isValid)
        timer.fire()
        XCTAssertEqual(ticker.fires, 1, "a hidden dashboard must not wake the app")
    }

    func testShowingAgainCatchesUpAtOnceAndNeverStacksTimers() {
        var clock = Date(timeIntervalSince1970: 1_000)
        var scheduledTimers: [Timer] = []
        let ticker = SecondTicker(clock: { clock }, schedule: { scheduledTimers.append($0) })
        ticker.setVisible(true)
        ticker.setVisible(false)
        clock = Date(timeIntervalSince1970: 5_000)
        ticker.setVisible(true)
        XCTAssertEqual(ticker.now, clock, "the strip shows the current time the moment it reappears")
        ticker.setVisible(true)
        XCTAssertEqual(scheduledTimers.count, 2, "a second setVisible(true) must not add a second timer")
        XCTAssertEqual(scheduledTimers.filter(\.isValid).count, 1)
        ticker.setVisible(false)
    }
}
