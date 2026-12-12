import Combine
import XCTest
@testable import AIUsageDashboardCore

/// WP-C AC 4: the status strip's 1 Hz clock runs only while the dashboard is on screen.
@MainActor
final class SecondTickerTests: XCTestCase {
    private func settle() {
        let turn = expectation(description: "main queue turn")
        DispatchQueue.main.async { turn.fulfill() }
        wait(for: [turn], timeout: 2)
    }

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
        settle()
        XCTAssertEqual(ticker.fires, 1)
        XCTAssertEqual(ticker.now, clock)

        ticker.setVisible(false)
        XCTAssertFalse(ticker.isRunning)
        XCTAssertFalse(timer.isValid)
        timer.fire()
        settle()
        XCTAssertEqual(ticker.fires, 1, "a hidden dashboard must not wake the app")
    }

    func testATimerFiredOffTheMainThreadTicksOnMainAndNeverTraps() throws {
        var scheduledTimer: Timer?
        var clock = Date(timeIntervalSince1970: 1_000)
        let ticker = SecondTicker(clock: { clock }, schedule: { scheduledTimer = $0 })
        ticker.setVisible(true)
        defer { ticker.setVisible(false) }
        let timer = try XCTUnwrap(scheduledTimer)
        clock = Date(timeIntervalSince1970: 1_001)
        let ticked = expectation(description: "off-main timer updates the clock on main")
        let observation = ticker.$now.dropFirst().sink { _ in
            XCTAssertTrue(Thread.isMainThread)
            ticked.fulfill()
        }
        defer { observation.cancel() }

        DispatchQueue.global().async { timer.fire() }
        wait(for: [ticked], timeout: 2)

        XCTAssertEqual(ticker.fires, 1)
        XCTAssertEqual(ticker.now, clock)
    }

    func testATickQueuedBeforeHidingDoesNotUpdateTheClock() throws {
        var scheduledTimer: Timer?
        var clock = Date(timeIntervalSince1970: 1_000)
        let ticker = SecondTicker(clock: { clock }, schedule: { scheduledTimer = $0 })
        ticker.setVisible(true)
        let timer = try XCTUnwrap(scheduledTimer)
        let visibleDate = ticker.now
        clock = Date(timeIntervalSince1970: 1_001)

        timer.fire()
        ticker.setVisible(false)
        settle()

        XCTAssertEqual(ticker.fires, 0, "hiding must discard a queued tick")
        XCTAssertEqual(ticker.now, visibleDate)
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
